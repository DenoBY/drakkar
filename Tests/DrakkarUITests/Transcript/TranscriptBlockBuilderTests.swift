import DrakkarModel
import Foundation
import Testing

@testable import DrakkarUI

@Suite("Transcript blocks")
struct TranscriptBlockBuilderTests {
    let builder = TranscriptBlockBuilder(root: "/work/app", home: "/Users/me", timeZone: .gmt)

    private func shown(_ content: TranscriptBlockContent, expanded: Bool = false) -> [String] {
        content.lines.filter { $0.visibility.isShown(expanded: expanded) }.map(\.text)
    }

    @Test("A prompt is a card with its time on a 24-hour clock")
    func prompt() {
        let date = Date(timeIntervalSince1970: 14 * 3600 + 2 * 60)
        let content = builder.content(of: .prompt(text: "Go.\nNow", date: date))
        #expect(content.kind == .prompt(time: "14:02"))
        #expect(content.lines.map(\.text) == ["Go.", "Now"])
    }

    @Test("Pastes are folded rows inside the prompt card, after the typed text")
    func promptPastes() {
        let typed = builder.content(of: .prompt(text: "Why?", date: nil, pastes: ["a\nb"]))
        #expect(shown(typed) == ["Why?", "▸ Pasted text · 2 lines"])
        #expect(shown(typed, expanded: true) == ["Why?", "▾ Pasted text · 2 lines", "  a", "  b"])
        let only = builder.content(of: .prompt(text: "", date: nil, pastes: ["a"]))
        #expect(shown(only) == ["▸ Pasted text · 1 line"])
    }

    @Test("Output folds by rows from its first line, three rows kept")
    func foldedOutput() {
        let output = (1...8).map { "line \($0)" }.joined(separator: "\n")
        let call = ToolCall(id: "1", name: "Bash", argument: "make", output: output, state: .succeeded)
        let content = builder.content(of: .toolCall(call))
        #expect(content.lines.map(\.text) == ["Bash(make)"] + (1...8).map { "line \($0)" })
        #expect(content.rowFold?.line == 1)
        #expect(content.rowFold?.keep == 3)
        #expect(content.isFoldable)
        #expect(content.lines[0].gutter == .dot(.done))
        #expect(content.lines[1].gutter == .output)
    }

    @Test("A summary hides the output and unfolds it")
    func summary() {
        let call = ToolCall(
            id: "1",
            name: "Agent",
            argument: "Explore",
            output: "Report",
            summary: "Done (3 tool uses)",
            state: .succeeded
        )
        let content = builder.content(of: .toolCall(call))
        #expect(shown(content) == ["Agent(Explore)", "Done (3 tool uses)"])
        #expect(shown(content, expanded: true) == ["Agent(Explore)", "Done (3 tool uses)", "Report"])
        #expect(content.lines[1].isToggle)
    }

    @Test("Failed and rejected calls are red")
    func failures() {
        let failed = builder.content(
            of: .toolCall(ToolCall(id: "1", name: "Bash", argument: "x", output: "boom", state: .failed))
        )
        #expect(failed.lines[0].gutter == .dot(.error))
        #expect(failed.lines[1].runs[0].ink == .error)
        let rejected = builder.content(
            of: .toolCall(ToolCall(id: "2", name: "Write", argument: "/work/app/a.txt", state: .rejected))
        )
        #expect(rejected.lines.map(\.text) == ["Write(a.txt)", "Rejected by user"])
    }

    @Test("By role, a plan shows its Markdown, hidden output nothing and a refused question its header")
    func roles() {
        let plan = ToolCall(id: "1", name: "Propose", argument: "# Plan\n\nStep one", state: .succeeded, role: .plan)
        #expect(shown(builder.content(of: .toolCall(plan))) == ["Propose", "Plan", "Step one"])
        let hidden = ToolCall(
            id: "2",
            name: "Load",
            argument: "review",
            output: "Loading review",
            state: .succeeded,
            role: .hiddenOutput
        )
        #expect(shown(builder.content(of: .toolCall(hidden))) == ["Load(review)"])
        let question = ToolCall(
            id: "3",
            name: "Ask",
            argument: "Which one?",
            state: .rejected,
            displayName: "User refused the questions",
            role: .question
        )
        #expect(shown(builder.content(of: .toolCall(question))) == ["User refused the questions"])
    }

    @Test("A long command shows two lines and an ellipsis")
    func multilineArgument() {
        let call = ToolCall(id: "1", name: "Bash", argument: "a\nb\nc", state: .pending)
        #expect(builder.content(of: .toolCall(call)).lines.map(\.text) == ["Bash(a", "  b…)"])
    }

    @Test("Paths are relative to the project and use ~ in the home folder")
    func paths() {
        #expect(builder.displayPath("/work/app/src/a.swift") == "src/a.swift")
        #expect(builder.displayPath("/Users/me/notes.md") == "~/notes.md")
        #expect(builder.displayPath("/etc/hosts") == "/etc/hosts")
        #expect(builder.displayPath("/work/application/x") == "/work/application/x")
    }

    /// A hunk of `kinds` from line `start`: `c` context, `-` removed, `+` added; each line's text is its kind and index.
    private func hunk(_ kinds: String, start: Int) -> Hunk {
        var old = start
        var new = start
        let lines = kinds.enumerated().map { index, kind in
            switch kind {
            case "-":
                defer { old += 1 }
                return DiffLine(kind: .removed, text: "r\(index)", oldNumber: old, newNumber: nil)
            case "+":
                defer { new += 1 }
                return DiffLine(kind: .added, text: "a\(index)", oldNumber: nil, newNumber: new)
            default:
                defer { (old, new) = (old + 1, new + 1) }
                return DiffLine(kind: .context, text: "c\(index)", oldNumber: old, newNumber: new)
            }
        }
        let oldCount = lines.count { $0.kind != .added }
        let newCount = lines.count { $0.kind != .removed }
        return Hunk(oldStart: start, oldCount: oldCount, newStart: start, newCount: newCount, header: "", lines: lines)
    }

    private func edit(_ hunks: [Hunk]) -> TranscriptBlockContent {
        let additions = hunks.flatMap(\.lines).count { $0.kind == .added }
        let deletions = hunks.flatMap(\.lines).count { $0.kind == .removed }
        let edit = FileEdit(id: "1", path: "/work/app/a.py", hunks: hunks, additions: additions, deletions: deletions)
        return builder.content(of: .edit(edit))
    }

    @Test("A folded edit shows five rows from its first change, then counts the lines it hides")
    func edit() {
        let content = edit([hunk("ccc--++ccc", start: 40)])
        #expect(
            shown(content) == [
                "Update(a.py)", "Updated a.py with 2 additions and 2 removals", "r3", "r4", "a5", "a6", "c7",
                "… +5 lines",
            ]
        )
        #expect(
            shown(content, expanded: true) == [
                "Update(a.py)", "Updated a.py with 2 additions and 2 removals",
                "c0", "c1", "c2", "r3", "r4", "a5", "a6", "c7", "c8", "c9", "▾ 5 more lines",
            ]
        )
        let removed = content.lines[5]
        #expect(removed.fill == .removed)
        #expect(removed.level == 1)
        #expect(!removed.wraps)
        guard case .line(let line, let numbers) = removed.diff else {
            Issue.record("expected a diff line, got \(String(describing: removed.diff))")
            return
        }
        #expect((line.oldNumber, line.newNumber) == (43, nil))
        #expect(numbers == TranscriptDiffNumbers(maxNumber: 47, hasOldNumbers: true))
    }

    @Test("A change near the end moves the window up to keep five rows; a short edit does not fold")
    func editWindow() {
        #expect(shown(edit([hunk("cccccc+c", start: 1)])).dropFirst(2) == ["c3", "c4", "c5", "a6", "c7", "… +3 lines"])
        #expect(shown(edit([hunk("ccc+cc", start: 1)])).dropFirst(2) == ["c0", "c1", "c2", "a3", "c4", "c5"])
    }

    @Test("Hunks are apart by Review's strip, which the fold does not count; none before the first or after the last")
    func editHunks() {
        let content = edit([hunk("c+cc", start: 40), hunk("cc-c", start: 60)])
        let rows = content.lines.dropFirst(2)
        let code = ["c0", "a1", "c2", "c3", "", "c0", "c1", "r2", "c3"]
        #expect(rows.map(\.text) == code + ["… +4 lines", "▾ 4 more lines"])
        // The first hunk ends at new line 43; 44–59 are left out until the second.
        let strip = content.lines[6]
        #expect(strip.diff == .fold(DiffFold(gap: 1, hiddenCount: 16, canExpand: false)))
        #expect(DiffFold(gap: 1, hiddenCount: 16, canExpand: false).label == "16 unchanged lines")
        // Folded: the strip takes one of the five rows from the first change, and is not counted.
        #expect(shown(content).dropFirst(2) == ["a1", "c2", "c3", "", "c0", "… +4 lines"])
    }

    @Test("Removals are counted with the right plural")
    func editCounts() {
        let line = DiffLine(kind: .removed, text: "x", oldNumber: 1, newNumber: nil)
        let hunk = Hunk(oldStart: 1, oldCount: 1, newStart: 1, newCount: 0, header: "", lines: [line])
        let edit = FileEdit(id: "1", path: "a", hunks: [hunk], additions: 1, deletions: 1)
        #expect(builder.content(of: .edit(edit)).lines[1].text == "Updated a with 1 addition and 1 removal")
        #expect(builder.content(of: .edit(edit)).lines[2].text == "x")
    }

    @Test("A new file shows its lines as added, with only the new numbers")
    func newFile() {
        let lines = (1...3).map { (number: Int) in
            DiffLine(kind: .added, text: "x\(number)", oldNumber: nil, newNumber: number)
        }
        let hunk = Hunk(oldStart: 0, oldCount: 0, newStart: 1, newCount: 3, header: "", lines: lines)
        let edit = FileEdit(
            id: "1",
            displayName: "Write",
            path: "/work/app/t.py",
            hunks: [hunk],
            additions: 3,
            deletions: 0,
            createsFile: true
        )
        let content = builder.content(of: .edit(edit))
        #expect(shown(content) == ["Write(t.py)", "Wrote 3 lines", "x1", "x2", "x3"])
        #expect(content.lines[2].fill == .added)
        #expect(
            content.lines[2].diff
                == .line(
                    DiffRowLine(kind: .added, text: "x1", oldNumber: nil, newNumber: 1, change: .added),
                    numbers: TranscriptDiffNumbers(maxNumber: 3, hasOldNumbers: false)
                )
        )
    }

    @Test("Diff code is coloured by its language, its changed words marked")
    func editColours() {
        let hunk = Hunk(
            oldStart: 1,
            oldCount: 1,
            newStart: 1,
            newCount: 1,
            header: "",
            lines: [
                DiffLine(kind: .removed, text: "x = None", oldNumber: 1, newNumber: nil),
                DiffLine(kind: .added, text: "x = 1", oldNumber: nil, newNumber: 1),
            ]
        )
        let content = builder.content(
            of: .edit(FileEdit(id: "1", path: "a.py", hunks: [hunk], additions: 1, deletions: 1))
        )
        let removed = content.lines[2].runs
        let added = content.lines[3].runs
        #expect(removed.contains { $0.text == "None" && $0.mark == .removedWord })
        #expect(added.contains { $0.text == "1" && $0.mark == .addedWord })
        #expect(added.contains { if case .syntax = $0.ink { true } else { false } })
        #expect(!removed.contains { $0.text.contains("x") && $0.mark != nil })
    }

    @Test("Exploration folds its calls under one summary line")
    func exploration() {
        let calls = [
            ToolCall(
                id: "1",
                name: "Read",
                argument: "/work/app/a.py",
                summary: "Read 12 lines",
                state: .succeeded,
                category: .read
            ),
            ToolCall(
                id: "2",
                name: "Grep",
                argument: "open",
                output: "Found 2 files",
                state: .succeeded,
                category: .search
            ),
        ]
        let content = builder.content(of: .exploration(Exploration(calls: calls)))
        #expect(shown(content) == ["Searched for 1 pattern, read 1 file"])
        #expect(shown(content, expanded: true).dropFirst() == ["Read(a.py) · 12 lines", "Grep(open) · Found 2 files"])
        #expect(content.lines[0].isToggle)
    }

    @Test("A rewritten file is headed Write, not Update")
    func writeEdit() {
        let line = DiffLine(kind: .added, text: "x", oldNumber: nil, newNumber: 1)
        let hunk = Hunk(oldStart: 1, oldCount: 0, newStart: 1, newCount: 1, header: "", lines: [line])
        let edit = FileEdit(
            id: "1",
            displayName: "Write",
            path: "/work/app/a.py",
            hunks: [hunk],
            additions: 1,
            deletions: 0
        )
        let content = builder.content(of: .edit(edit))
        #expect(shown(content)[0] == "Write(a.py)")
        #expect(content.lines[0].hanging == "Write(".count)
    }

    @Test("An interruption is red; notices are muted, whatever their text")
    func notices() {
        let interrupted = builder.content(of: .interruption)
        #expect(interrupted.lines[0].text == "Interrupted by user")
        #expect(interrupted.lines[0].runs[0].ink == .error)
        let lookalike = builder.content(of: .notice(text: "Interrupted by user", isError: false))
        #expect(lookalike.lines[0].runs[0].ink == .muted)
        let compacted = builder.content(of: .notice(text: "Conversation compacted", isError: false))
        #expect(compacted.lines[0].runs[0].ink == .muted)
    }

    @Test("A task report does not repeat its header")
    func task() {
        let call = ToolCall(id: "1", name: "Agent", argument: "Explore", state: .succeeded)
        let same = builder.content(
            of: .task(BackgroundTask(call: call, status: .completed, summary: "Agent(Explore) finished"))
        )
        #expect(same.lines.map(\.text) == ["Agent(Explore) finished"])
        let other = builder.content(of: .task(BackgroundTask(call: nil, status: .failed, summary: "Out of memory")))
        #expect(other.lines.map(\.text) == ["Background task failed", "Out of memory"])
        #expect(other.lines[0].gutter == .dot(.error))
    }

    @Test("Tabs become spaces so columns stay countable")
    func tabs() {
        let line = TranscriptLine([TranscriptRun(text: "a\tb", ink: .terminal)], level: 0)
        #expect(line.text == "a    b")
    }

    @Test("Task changes show the list header, then each task with its mark")
    func tasks() {
        let change = TaskListChange(
            tasks: [
                TaskListEntry(id: "1", subject: "Write a", status: .completed),
                TaskListEntry(id: "2", subject: "Write b", status: .inProgress),
                TaskListEntry(id: "3", subject: "Write c", status: .pending),
            ],
            done: 1,
            inProgress: 1,
            open: 1
        )
        let content = builder.content(of: .tasks(change))
        #expect(
            content.lines.map(\.text) == [
                "3 tasks (1 done, 1 in progress, 1 open)", "✔ Write a", "◼ Write b", "◻ Write c",
            ]
        )
        #expect(content.lines[1].runs[1].isStruck)
        #expect(content.lines[2].runs[0].ink == .accent)
        #expect(content.lines[1].gutter == .output)
    }

    @Test("A short peer message stays on one line; a long one goes under the sender, folded by rows")
    func peerMessages() {
        let short = builder.content(of: .peerMessage(sender: "helper", text: "Done"))
        #expect(short.lines.map(\.text) == ["Message from @helper: Done"])
        #expect(short.lines[0].gutter == .peer)
        let long = builder.content(of: .peerMessage(sender: "helper", text: "Line 1\nLine 2"))
        #expect(long.lines.map(\.text) == ["Message from @helper", "Line 1", "Line 2"])
        #expect(long.rowFold?.line == 1)
    }

    @Test("A recap is one muted italic line")
    func recap() {
        let content = builder.content(of: .recap("Tests pass."))
        #expect(content.lines.map(\.text) == ["recap: Tests pass."])
        #expect(content.lines[0].gutter == .recap)
        #expect(content.lines[0].runs[0].isItalic)
    }
}

import Foundation
import Testing

@testable import DrakkarModel
@testable import DrakkarServices

private typealias Fixture = TranscriptFixtures

private func parse(_ records: [[String: Any]]) -> [TranscriptItem] {
    TranscriptParser.parse(Fixture.jsonl(records))
}

/// A call with its result, named and grouped as the parser does it.
private func parsed(
    id: String,
    name: String,
    argument: String,
    output: String = "",
    summary: String? = nil,
    state: ToolCall.State
) -> ToolCall {
    var call = ToolNames.call(id: id, name: name, argument: argument)
    call.output = output
    call.summary = summary
    call.state = state
    return call
}

private func calls(_ items: [TranscriptItem]) -> [ToolCall] {
    items.compactMap {
        if case .toolCall(let call) = $0 { call } else { nil }
    }
}

private func date(_ text: String) -> Date? {
    try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
}

@Suite("Transcript parser")
struct TranscriptParserTests {
    @Test("A realistic session renders as Claude Code shows its active branch")
    func realisticSession() {
        let items = TranscriptParser.parse(Fixture.sessionData)
        let edit = FileEdit(
            id: "toolu_edit",
            path: "/Users/dev/Projects/sundial/sundial/core.py",
            hunks: [
                Hunk(
                    oldStart: 2,
                    oldCount: 3,
                    newStart: 2,
                    newCount: 3,
                    header: "",
                    lines: [
                        DiffLine(kind: .context, text: "", oldNumber: 2, newNumber: 2),
                        DiffLine(kind: .removed, text: "def solar_noon(longitude):", oldNumber: 3, newNumber: nil),
                        DiffLine(
                            kind: .added,
                            text: "def solar_noon(longitude: float) -> float:",
                            oldNumber: nil,
                            newNumber: 3
                        ),
                        DiffLine(kind: .context, text: "    return 720 - 4 * longitude", oldNumber: 4, newNumber: 4),
                    ]
                )
            ],
            additions: 1,
            deletions: 1
        )
        let expected: [TranscriptItem] = [
            .prompt(text: "Fix the failing test in sundial/core.py", date: date("2026-10-12T14:02:00.000Z")),
            .answer(markdown: "Let me find the test first."),
            .exploration(
                Exploration(calls: [
                    parsed(
                        id: "toolu_grep",
                        name: "Grep",
                        argument: "def solar_noon",
                        output: "sundial/core.py:36:def solar_noon(longitude: float) -> float:",
                        state: .succeeded
                    ),
                    parsed(
                        id: "toolu_read",
                        name: "Read",
                        argument: "/Users/dev/Projects/sundial/sundial/core.py",
                        output: "1\timport math\n2\n3\tdef solar_noon(longitude):\n4\t    return 720 - 4 * longitude",
                        summary: "Read 42 lines",
                        state: .succeeded
                    ),
                ])
            ),
            .edit(edit),
            .toolCall(
                parsed(
                    id: "toolu_test",
                    name: "Bash",
                    argument: "python -m pytest tests/test_core.py -q",
                    output: "Exit code 1\nFAILED tests/test_core.py::test_noon\n1 failed, 4 passed in 0.52s",
                    state: .failed
                )
            ),
            .answer(markdown: "One test still fails: `test_noon` expects a float."),
            .prompt(text: "File an issue for it", date: date("2026-10-12T14:04:00.000Z")),
            .toolCall(
                parsed(
                    id: "toolu_mcp",
                    name: "mcp__github__create_issue",
                    argument: "dev/sundial",
                    state: .rejected
                )
            ),
            .interruption,
        ]
        #expect(items == expected)
    }

    @Test("Feeding the file in small chunks gives the same transcript")
    func chunkedInput() {
        var parser = TranscriptParser()
        let data = Fixture.sessionData
        var offset = 0
        while offset < data.count {
            parser.append(data.subdata(in: offset..<min(offset + 7, data.count)))
            offset += 7
        }
        parser.finish()
        #expect(parser.items() == TranscriptParser.parse(data))
    }

    @Test(
        "Items after every appended line are those of the file read whole up to it",
        arguments: [
            Fixture.sessionData,
            Fixture.jsonl([
                Fixture.user("u0", "Build both"),
                Fixture.assistant("a1", [Fixture.toolUse("t1", "Bash", ["command": "make one"])]),
                Fixture.assistant("a2", [Fixture.toolUse("t2", "Bash", ["command": "make two"])]),
                Fixture.result("u1", "t1", "first").merging(["parentUuid": "a1"]) { $1 },
                Fixture.result("u2", "t2", "second").merging(["parentUuid": "a2"]) { $1 },
                Fixture.assistant("a3", [Fixture.text("Both built")]),
                Fixture.user("u3", "Old prompt"),
                Fixture.assistant("a4", [Fixture.text("Old answer")]),
                Fixture.user("u4", "New prompt").merging(["parentUuid": "a3"]) { $1 },
                Fixture.assistant("a5", [Fixture.text("New answer")]),
            ]),
            Fixture.jsonl([
                Fixture.user("u1", "Before compaction"),
                Fixture.assistant("a1", [Fixture.text("Earlier answer")]),
                [
                    "type": "system", "subtype": "compact_boundary", "uuid": "b1", "parentUuid": NSNull(),
                    "logicalParentUuid": "a1", "content": "Conversation compacted",
                ],
                Fixture.user("u2", "After compaction"),
                // Named as a parent before it comes, then repeated: both change records built before.
                Fixture.result("r1", "t9", "early").merging(["parentUuid": "late"]) { $1 },
                Fixture.assistant("late", [Fixture.toolUse("t9", "Read", ["file_path": "/a"])])
                    .merging(["parentUuid": "u2"]) { $1 },
                Fixture.assistant("a2", [Fixture.text("Answer")]).merging(["parentUuid": "late"]) { $1 },
                Fixture.assistant("a2", [Fixture.text("Answer again")]).merging(["parentUuid": "u1"]) { $1 },
            ]),
        ]
    )
    func growingFile(data: Data) {
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        var parser = TranscriptParser()
        var read = Data()
        for line in lines.dropLast() {
            let chunk = Data(line) + Data("\n".utf8)
            read += chunk
            parser.append(chunk)
            #expect(parser.items() == TranscriptParser.parse(read))
        }
    }

    @Test("A last line without a newline is read only after finish")
    func lastLineWithoutNewline() {
        let line = Fixture.line(Fixture.user("u1", "Hello"))
        var parser = TranscriptParser()
        parser.append(Data(line.utf8))
        #expect(parser.items().isEmpty)
        parser.finish()
        #expect(parser.items() == [.prompt(text: "Hello", date: date("2026-10-12T14:00:00.000Z"))])
    }

    @Test("A call without a result is pending until the result is appended")
    func pendingCallResolvesLater() {
        var parser = TranscriptParser()
        parser.append(Fixture.jsonl([Fixture.assistant("a1", [Fixture.toolUse("t1", "Bash", ["command": "make"])])]))
        #expect(calls(parser.items()).map(\.state) == [.pending])
        parser.append(
            Data((Fixture.line(["parentUuid": "a1"].merging(Fixture.result("u1", "t1", "ok")) { $1 }) + "\n").utf8)
        )
        #expect(calls(parser.items()).map(\.state) == [.succeeded])
        #expect(calls(parser.items()).map(\.output) == ["ok"])
    }

    @Test("Parallel calls get their own results, matched by id")
    func parallelCalls() {
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Bash", ["command": "make one"])]),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Bash", ["command": "make two"])]),
            Fixture.result("u1", "t2", "second"),
            Fixture.result("u2", "t1", "first"),
        ])
        #expect(calls(items).map(\.argument) == ["make one", "make two"])
        #expect(calls(items).map(\.output) == ["first", "second"])
    }

    @Test("Results of parallel calls hung under their own calls are not a dead branch")
    func parallelResultsOnSideBranches() {
        // As Claude Code writes them: each result's parent is its own call, the branch goes on from the last.
        let items = parse([
            Fixture.user("u0", "Build both"),
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Bash", ["command": "make one"])]),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Bash", ["command": "make two"])]),
            Fixture.result("u1", "t1", "first").merging(["parentUuid": "a1"]) { $1 },
            Fixture.result("u2", "t2", "second").merging(["parentUuid": "a2"]) { $1 },
            Fixture.assistant("a3", [Fixture.text("Both built")]),
            // An edited prompt: the old one hangs under a3 too but is not on the branch of the leaf.
            Fixture.user("u3", "Old prompt"),
            Fixture.user("u4", "New prompt").merging(["parentUuid": "a3"]) { $1 },
        ])
        #expect(calls(items).map(\.state) == [.succeeded, .succeeded])
        #expect(calls(items).map(\.output) == ["first", "second"])
        let prompts = items.compactMap { item -> String? in
            if case .prompt(let text, _, _) = item { text } else { nil }
        }
        #expect(prompts == ["Build both", "New prompt"])
    }

    @Test("Bad lines, unknown types and sidechain records are skipped")
    func tolerance() {
        var data = Data("garbage\n{\"type\":\"user\",\"message\":7}\n[1,2]\n".utf8)
        data.append(
            Fixture.jsonl([
                ["type": "file-history-snapshot", "messageId": "m1", "snapshot": ["files": []]],
                Fixture.user("u1", "Real prompt"),
                Fixture.user("side", "Subagent prompt", extra: ["isSidechain": true, "parentUuid": "u1"]),
            ])
        )
        #expect(TranscriptParser.parse(data) == [.prompt(text: "Real prompt", date: date("2026-10-12T14:00:00.000Z"))])
    }

    @Test("History before a compaction stays, the summary for the model does not")
    func compaction() {
        let items = parse([
            Fixture.user("u1", "Before compaction"),
            Fixture.assistant("a1", [Fixture.text("Earlier answer")]),
            Fixture.user("dead", "Dead branch before compaction", extra: ["parentUuid": "u1"]),
            [
                "type": "system", "subtype": "compact_boundary", "uuid": "b1", "parentUuid": NSNull(),
                "logicalParentUuid": "a1", "content": "Conversation compacted",
            ],
            Fixture.user(
                "u2",
                "This session is being continued…",
                extra: ["isCompactSummary": true, "parentUuid": "b1"]
            ),
            Fixture.user("u3", "After compaction"),
        ])
        #expect(
            items.map { item -> String in
                switch item {
                case .prompt(let text, _, _): "prompt: \(text)"
                case .answer(let text): "answer: \(text)"
                case .notice(let text, _): "notice: \(text)"
                default: "other"
                }
            } == [
                "prompt: Before compaction", "answer: Earlier answer", "notice: Conversation compacted",
                "prompt: After compaction",
            ]
        )
    }

    @Test("A patch longer than 200 lines is cut, its counters are not")
    func longPatchIsCut() {
        let lines = (1...150).map { "-old \($0)" } + (1...150).map { "+new \($0)" }
        let patch: [String: Any] = ["oldStart": 10, "oldLines": 150, "newStart": 10, "newLines": 150, "lines": lines]
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Edit", ["file_path": "/p/big.txt"])]),
            Fixture.result(
                "u1",
                "t1",
                "updated",
                toolUseResult: ["filePath": "/p/big.txt", "structuredPatch": [patch]]
            ),
        ])
        guard case .edit(let edit) = items.first else {
            Issue.record("expected an edit, got \(items)")
            return
        }
        #expect(edit.hunks.flatMap(\.lines).count == 200)
        #expect(edit.additions == 150)
        #expect(edit.deletions == 150)
        #expect(edit.hunks.first?.lines.last == DiffLine(kind: .added, text: "new 50", oldNumber: nil, newNumber: 59))
    }

    @Test("Write of a new file shows its content as added lines; Write over a file shows its diff")
    func writeCreateAndUpdate() {
        let update: [String: Any] = [
            "type": "update", "filePath": "/p/b.txt",
            "structuredPatch": [["oldStart": 1, "oldLines": 1, "newStart": 1, "newLines": 1, "lines": ["-a", "+b"]]],
        ]
        let items = parse([
            Fixture.assistant(
                "a1",
                [Fixture.toolUse("t1", "Write", ["file_path": "/p/a.txt", "content": "one\ntwo\r\nthree\n"])]
            ),
            Fixture.result(
                "u1",
                "t1",
                "File created",
                toolUseResult: ["type": "create", "filePath": "/p/a.txt", "structuredPatch": []]
            ),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Write", ["file_path": "/p/b.txt", "content": "b"])]),
            Fixture.result("u2", "t2", "File updated", toolUseResult: update),
        ])
        guard case .edit(let created) = items.first, case .edit(let edit) = items.last else {
            Issue.record("expected two edits, got \(items)")
            return
        }
        #expect(created.createsFile)
        #expect(created.path == "/p/a.txt")
        // A trailing newline ends the last line rather than starting a fourth.
        #expect((created.additions, created.deletions) == (3, 0))
        #expect(
            created.hunks.flatMap(\.lines) == [
                DiffLine(kind: .added, text: "one", oldNumber: nil, newNumber: 1),
                DiffLine(kind: .added, text: "two", oldNumber: nil, newNumber: 2),
                DiffLine(kind: .added, text: "three", oldNumber: nil, newNumber: 3),
            ]
        )
        #expect(edit.path == "/p/b.txt")
        #expect(edit.displayName == "Write")
        #expect(!edit.createsFile)
        #expect((edit.additions, edit.deletions) == (1, 1))
    }

    @Test("Write without its diff counts the lines it wrote, a trailing newline ending the last one")
    func writeWithoutPatch() {
        let items = parse([
            Fixture.assistant(
                "a1",
                [Fixture.toolUse("t1", "Write", ["file_path": "/p/a.txt", "content": "one\ntwo\nthree\n"])]
            ),
            Fixture.result("u1", "t1", "File written"),
        ])
        #expect(calls(items).map(\.summary) == ["Wrote 3 lines"])
    }

    @Test("A failed edit stays a failed call with its error")
    func failedEdit() {
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Edit", ["file_path": "/p/a.txt"])]),
            Fixture.result(
                "u1",
                "t1",
                "<tool_use_error>String to replace not found in file.</tool_use_error>",
                isError: true
            ),
        ])
        #expect(
            calls(items) == [
                parsed(
                    id: "t1",
                    name: "Edit",
                    argument: "/p/a.txt",
                    output: "String to replace not found in file.",
                    state: .failed
                )
            ]
        )
        #expect(calls(items).first?.displayName == "Update")
    }

    @Test("Answers to questions replace the tool result; Esc on them is a rejection")
    func askUserQuestion() {
        let answered: [String: Any] = [
            "questions": [["question": "Which layout?"], ["question": "Dark mode?"]],
            "answers": ["Dark mode?": "Yes", "Which layout?": "Split"],
        ]
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "AskUserQuestion", ["questions": []])]),
            Fixture.result("u1", "t1", "Your questions have been answered: …", toolUseResult: answered),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "AskUserQuestion", ["questions": []])]),
            Fixture.result("u2", "t2", "The user doesn't want to proceed", toolUseResult: "User rejected tool use"),
        ])
        #expect(calls(items).map(\.output) == ["· Which layout? → Split\n· Dark mode? → Yes", ""])
        #expect(calls(items).map(\.state) == [.succeeded, .rejected])
        #expect(calls(items).first?.displayName == "User answered Claude's questions:")
        #expect(calls(items).last?.displayName == "User rejected Claude's questions")
    }

    @Test("Agent results show Claude Code's summary; a background launch hides its metadata")
    func agentResults() {
        let done: [String: Any] = [
            "status": "completed", "totalToolUseCount": 3, "totalTokens": 25_480, "totalDurationMs": 65_400,
        ]
        let launched: [String: Any] = ["isAsync": true, "status": "async_launched", "agentId": "a1b2"]
        let items = parse([
            Fixture.assistant(
                "a1",
                [Fixture.toolUse("t1", "Agent", ["description": "Explore the repo", "prompt": "…"])]
            ),
            Fixture.result("u1", "t1", [Fixture.text("Report")], toolUseResult: done),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Agent", ["description": "Draw a board", "prompt": "…"])]),
            Fixture.result(
                "u2",
                "t2",
                [Fixture.text("Async agent launched successfully.\nagentId: a1b2")],
                toolUseResult: launched
            ),
        ])
        #expect(
            calls(items).map(\.summary) == ["Done (3 tool uses · 25.5k tokens · 1m 5s)", "Running in background"]
        )
        #expect(calls(items).map(\.output) == ["Report", ""])
    }

    @Test("An agent's report loses the frame Claude Code wraps it in for the model")
    func agentReportFrame() {
        let framed = """
            [Subagent hand-back] The text below is the final report of a subagent. The report follows:
              Found two bugs:
                - one in the parser
            agentId: ab12 (use SendMessage with to: 'ab12' to continue this agent)
            <usage>subagent_tokens: 23152
            tool_uses: 1
            duration_ms: 3113</usage>
            """
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Agent", ["description": "Find bugs"])]),
            Fixture.result("u1", "t1", [Fixture.text(framed)], toolUseResult: ["status": "completed"]),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Task", ["description": "Older agent"])]),
            Fixture.result("u2", "t2", [Fixture.text("Plain report\nagentId: cd34\n<usage>tool_uses: 2</usage>")]),
        ])
        #expect(calls(items).map(\.output) == ["Found two bugs:\n  - one in the parser", "Plain report"])
    }

    @Test("Background task reports name the call that started them")
    func backgroundTaskReports() {
        let report = """
            <task-notification>
            <task-id>a1b2</task-id>
            <tool-use-id>t1</tool-use-id>
            <status>failed</status>
            <summary>Agent "Draw a board" failed</summary>
            </task-notification>
            """
        let queued: [String: Any] = [
            "type": "queued_command", "commandMode": "task-notification",
            "prompt": "<task-notification><tool-use-id>t9</tool-use-id><status>completed</status>"
                + "<summary>Background command finished</summary></task-notification>",
        ]
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Agent", ["description": "Draw a board"])]),
            Fixture.result("u1", "t1", "launched", toolUseResult: ["isAsync": true, "status": "async_launched"]),
            Fixture.user("u2", report, extra: ["origin": ["kind": "task-notification"]]),
            Fixture.attachment("at1", queued),
        ])
        let tasks = items.compactMap { item -> BackgroundTask? in
            if case .task(let task) = item { task } else { nil }
        }
        #expect(tasks.map(\.status) == [.failed, .completed])
        #expect(tasks.map(\.summary) == ["Agent \"Draw a board\" failed", "Background command finished"])
        #expect(tasks.map(\.call?.argument) == ["Draw a board", nil])
        #expect(tasks.first?.isError == true)
        #expect(!items.contains { if case .prompt = $0 { true } else { false } })
    }

    @Test("An agent's hand-back places its report before the answer that uses it")
    func agentHandback() {
        let launched: [String: Any] = ["isAsync": true, "status": "async_launched", "agentId": "ag1"]
        let handback: [String: Any] = [
            "isMeta": true,
            "origin": ["kind": "peer", "from": "ag1", "handback": true, "body": "Report"],
        ]
        let notice = """
            <task-notification><task-id>ag1</task-id><tool-use-id>t1</tool-use-id>
            <status>completed</status><summary>Agent "Find the bug" finished</summary></task-notification>
            """
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Agent", ["description": "Find the bug"])]),
            Fixture.result("u1", "t1", "launched", toolUseResult: launched),
            Fixture.assistant("a2", [Fixture.text("Started it")]),
            Fixture.user("u2", "Another Claude session sent a message: report", extra: handback),
            Fixture.assistant("a3", [Fixture.text("The bug is in the parser")]),
            Fixture.user("u3", notice, extra: ["origin": ["kind": "task-notification"]]),
        ])
        #expect(items.count == 4)
        guard items.count == 4, case .task(let task) = items[2] else {
            Issue.record("No report after the first answer")
            return
        }
        #expect(task.summary == "Agent \"Find the bug\" finished")
        #expect(task.call?.argument == "Find the bug")
        #expect(items[3] == .answer(markdown: "The bug is in the parser"))
    }

    @Test("A message typed while Claude works is a prompt; a message from a peer session is not")
    func queuedPrompts() {
        let items = parse([
            Fixture.attachment(
                "at1",
                [
                    "type": "queued_command", "commandMode": "prompt", "origin": ["kind": "human"],
                    "prompt": "Also add a test",
                ]
            ),
            Fixture.attachment(
                "at2",
                [
                    "type": "queued_command", "commandMode": "prompt", "origin": ["kind": "human"],
                    "prompt": [Fixture.text("[Image #7] like this"), ["type": "image", "source": ["data": "iVBO"]]],
                ]
            ),
            Fixture.attachment(
                "at3",
                [
                    "type": "queued_command", "commandMode": "prompt", "origin": ["kind": "peer"],
                    "prompt": "From a peer",
                ]
            ),
        ])
        let prompts = items.compactMap { item -> String? in
            if case .prompt(let text, _, _) = item { text } else { nil }
        }
        #expect(prompts == ["Also add a test", "[Image #7] like this"])
    }

    @Test("Meta records add image attachments and nothing else")
    func metaRecords() {
        let items = parse([
            Fixture.user(
                "u1",
                [Fixture.text("[Image #3] what is wrong here?"), ["type": "image", "source": ["data": "iVBO"]]]
            ),
            Fixture.user(
                "m1",
                [Fixture.text("[Image: source: /tmp/claude/images/3.png]")],
                extra: ["isMeta": true]
            ),
            Fixture.user(
                "m2",
                "<local-command-caveat>Caveat: the messages below were generated by the user</local-command-caveat>",
                extra: ["isMeta": true]
            ),
        ])
        #expect(
            items == [
                .prompt(text: "[Image #3] what is wrong here?", date: date("2026-10-12T14:00:00.000Z")),
                .attachment(label: "[Image #3]"),
            ]
        )
    }

    @Test("Slash commands show as typed with their output under them; reminders are dropped")
    func slashCommandsAndNoise() {
        let items = parse([
            Fixture.user(
                "u1",
                "<command-message>model</command-message>\n<command-name>/model</command-name>\n<command-args>opus</command-args>"
            ),
            Fixture.user("u2", "<local-command-stdout>Set model to \u{1B}[1mopus\u{1B}[22m</local-command-stdout>"),
            Fixture.user("u3", "Check it<system-reminder>Do not mention this</system-reminder>"),
            Fixture.user("u4", "<command-name>/compact</command-name>"),
            Fixture.user("u5", "<local-command-stdout>Compacted (ctrl+o to see full summary)</local-command-stdout>"),
            Fixture.user("u6", "<command-name>/feedback</command-name>"),
            Fixture.user("u7", "<local-command-stdout>(no content)</local-command-stdout>"),
            Fixture.user("u8", "<local-command-stderr>Unknown model</local-command-stderr>"),
        ])
        #expect(
            items == [
                .prompt(text: "/model opus", date: date("2026-10-12T14:00:00.000Z")),
                .notice(text: "Set model to opus", isError: false),
                .prompt(text: "Check it", date: date("2026-10-12T14:00:00.000Z")),
                .prompt(text: "/compact", date: date("2026-10-12T14:00:00.000Z")),
                .notice(text: "Compacted", isError: false),
                .prompt(text: "/feedback", date: date("2026-10-12T14:00:00.000Z")),
                .notice(text: "Unknown model", isError: true),
            ]
        )
    }

    @Test("System notices Claude Code prints become notices, a recap a recap; other system records are skipped")
    func systemNotices() {
        let items = parse([
            Fixture.user("u1", "Go on"),
            [
                "type": "system", "subtype": "informational", "uuid": "s1", "level": "notice",
                "content": "Usage limit reached · continuing automatically",
            ],
            [
                "type": "system", "subtype": "model_refusal_fallback", "uuid": "s2", "level": "warning",
                "content": "Switched model",
            ],
            ["type": "system", "subtype": "turn_duration", "uuid": "s3", "durationMs": 1200],
            ["type": "system", "subtype": "away_summary", "uuid": "s4", "content": "Recap"],
        ])
        #expect(
            Array(items.dropFirst()) == [
                .notice(text: "Usage limit reached · continuing automatically", isError: false),
                .notice(text: "Switched model", isError: false),
                .recap("Recap"),
            ]
        )
    }

    @Test("Pasted blocks become tidy pastes of the prompt; typed words stay")
    func pastedContent() {
        let text =
            "Why \n\n<pasted_content id=\"a1\">\n\n\nfirst\n\n\n\n\nsecond\n\n</pasted_content id=\"a1\">\n\n and "
            + "<pasted_content id=\"b2\">\nthird\n</pasted_content id=\"b2\"> ?"
        let items = parse([Fixture.user("u1", text)])
        #expect(items.count == 1)
        guard case .prompt(let prompt, _, let pastes) = items[0] else {
            Issue.record("no prompt")
            return
        }
        #expect(prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ") == "Why and ?")
        #expect(pastes == ["first\n\nsecond", "third"])
    }

    @Test("A paste without a closing tag runs to the end; a paste-only prompt has no typed text")
    func unterminatedPaste() {
        let items = parse([Fixture.user("u1", "<pasted_content id=\"x\">\nline 1\nline 2\n")])
        #expect(items.count == 1)
        guard case .prompt(let prompt, _, let pastes) = items[0] else {
            Issue.record("no prompt")
            return
        }
        #expect(prompt.isEmpty)
        #expect(pastes == ["line 1\nline 2"])
    }

    @Test("API errors are error notices, not answers")
    func apiError() {
        let items = parse([
            Fixture.assistant("a1", [Fixture.text("API Error: Rate limit reached")], extra: ["isApiErrorMessage": true])
        ])
        #expect(items == [.notice(text: "API Error: Rate limit reached", isError: true)])
    }

    @Test("Tool output loses ANSI codes and control characters and is cut to 200 lines")
    func outputCleanup() {
        let long = (1...300).map { "line \($0)   " }.joined(separator: "\n")
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Bash", ["command": "make"])]),
            Fixture.result("u1", "t1", "\u{1B}[1;32mok\u{1B}[0m\r\n\u{1B}]0;title\u{07}done\u{7}"),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Bash", ["command": "seq"])]),
            Fixture.result("u2", "t2", long),
        ])
        #expect(calls(items).first?.output == "ok\ndone")
        let lines = calls(items).last?.output.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines?.count == 200)
        #expect(lines?.last == "line 200")
    }

    @Test("Reminders Claude Code appends to tool output for the model are dropped")
    func outputReminders() {
        let cut = String(repeating: "x", count: 19_980) + "\n<system-reminder>Cut by the limit"
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "mcp__db__query", ["query": "select 1"])]),
            Fixture.result("u1", "t1", "1 row\n\n<system-reminder>\nMind the cost\n</system-reminder>\n"),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Bash", ["command": "cat big"])]),
            Fixture.result("u2", "t2", cut),
        ])
        #expect(calls(items).first?.output == "1 row")
        #expect(calls(items).last?.output.contains("<system-reminder>") == false)
    }

    @Test("ToolSearch output lists the tools it found")
    func toolReferences() {
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "ToolSearch", ["query": "select:WebFetch"])]),
            Fixture.result("u1", "t1", [["type": "tool_reference", "tool_name": "WebFetch"]]),
        ])
        #expect(calls(items).map(\.output) == ["WebFetch"])
    }

    @Test("A result whose call is not in the transcript is still shown")
    func orphanResult() {
        let items = parse([Fixture.result("u1", "gone", "output of an earlier call")])
        #expect(
            calls(items) == [
                ToolCall(id: "gone", name: "", argument: "", output: "output of an earlier call", state: .succeeded)
            ]
        )
    }
}

@Suite("Tool calls")
struct ToolCallTests {
    @Test(
        "Display names follow Claude Code",
        arguments: [
            ("mcp__github__create_issue", "github - create_issue"),
            ("mcp__plugin_x__do__it", "plugin_x - do__it"),
            ("mcp__solo", "solo"),
            ("Edit", "Update"),
            ("ExitPlanMode", "Updated plan"),
            ("Bash", "Bash"),
            ("", "tool"),
        ]
    )
    func displayNames(name: String, expected: String) {
        #expect(ToolNames.call(id: "t", name: name, argument: "").displayName == expected)
    }

    @Test(
        "Shell commands are classified by the program they run",
        arguments: [
            ("ls -la src", ToolCategory.list),
            ("cd src && rg TODO", .search),
            ("LC_ALL=C grep -n foo a.txt", .search),
            ("/usr/bin/find . -name '*.swift'", .search),
            ("tree -L 2", .list),
            ("git status", .command),
            ("cat a.txt | grep x", .command),
            ("", .command),
            ("ls && rm -rf build", .command),
            ("ls; rm x", .command),
            ("rg TODO || make", .command),
            ("ls | xargs rm", .command),
            ("find . -name '*.o' -delete", .command),
            ("find . -name '*.o' -exec rm {} +", .command),
            ("grep -rn foo . 2>&1 | sort | head -20", .search),
            ("grep 'a|b; c' x.txt", .search),
            ("ls src && tree -L 1", .list),
            ("cd src; ls &", .list),
            (#"grep "a\"b" x; rm -rf build"#, .command),
            (#"grep -n "say \"hi\" | a" notes.md"#, .search),
            (#"grep $'it\'s'; rm x"#, .command),
            ("fd -e o -x rm", .command),
            ("fd . build -X rm -rf", .command),
            ("rg --pre=./run.sh TODO", .command),
            ("find . -fprint list.txt", .command),
            ("grep -rn TODO . > notes.md", .command),
            ("ls >> files.txt", .command),
            ("ls $(rm -rf x)", .command),
            ("ls \"$(rm -rf x)\"", .command),
            ("ls `rm x`", .command),
            ("diff <(rm x) a", .command),
            ("grep -rn foo . 2>/dev/null | head", .search),
            ("ls > /dev/null 2>&1", .list),
            ("rg foo &>/dev/null", .search),
            ("grep 'a > b' x.txt", .search),
            ("grep -c x <<< \"$VAR\"", .search),
        ]
    )
    func bashCategories(command: String, expected: ToolCategory) {
        #expect(ToolNames.call(id: "t", name: "Bash", argument: command).category == expected)
    }

    @Test("Unknown tools show their most telling input")
    func unknownToolArgument() {
        let items = TranscriptParser.parse(
            Fixture.jsonl([
                Fixture.assistant(
                    "a1",
                    [Fixture.toolUse("t1", "mcp__db__run", ["project": "/p", "level": "info", "query": "select 1"])]
                ),
                Fixture.assistant("a2", [Fixture.toolUse("t2", "mcp__x__y", ["b": "second", "a": "first", "n": 3])]),
            ])
        )
        #expect(calls(items).map(\.argument) == ["select 1", "first"])
    }
}

@Suite("Exploration folding")
struct ExplorationTests {
    @Test("Consecutive searches, reads and listings fold; a failed read and other calls break the run")
    func folding() {
        let items = parse([
            Fixture.assistant("a1", [Fixture.toolUse("t1", "Grep", ["pattern": "foo"])]),
            Fixture.result("u1", "t1", "a.swift"),
            Fixture.assistant("a2", [Fixture.toolUse("t2", "Grep", ["pattern": "foo"])]),
            Fixture.result("u2", "t2", "a.swift"),
            Fixture.assistant("a3", [Fixture.toolUse("t3", "Glob", ["pattern": "**/*.md"])]),
            Fixture.result("u3", "t3", "README.md"),
            Fixture.assistant("a4", [Fixture.toolUse("t4", "Read", ["file_path": "/p/a.swift"])]),
            Fixture.result("u4", "t4", "1\tlet a = 1"),
            Fixture.assistant("a5", [Fixture.toolUse("t5", "Bash", ["command": "ls -la"])]),
            Fixture.result("u5", "t5", "a.swift"),
            Fixture.assistant("a6", [Fixture.toolUse("t6", "Read", ["file_path": "/p/missing.swift"])]),
            Fixture.result("u6", "t6", "File does not exist.", isError: true),
            Fixture.assistant("a7", [Fixture.toolUse("t7", "WebFetch", ["url": "https://example.com"])]),
            Fixture.result("u7", "t7", "Example Domain"),
        ])
        #expect(items.count == 3)
        guard case .exploration(let first) = items[0], case .toolCall(let failed) = items[1],
            case .exploration(let second) = items[2]
        else {
            Issue.record("unexpected items \(items)")
            return
        }
        #expect((first.patterns, first.reads, first.listings, first.fetches) == (2, 1, 1, 0))
        #expect(first.summary == "Searched for 2 patterns, read 1 file, listed 1 directory")
        #expect(failed.state == .failed)
        #expect(second.summary == "Fetched 1 URL")
    }
}

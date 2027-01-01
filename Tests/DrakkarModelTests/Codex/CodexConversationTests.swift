import Foundation
import Testing

@testable import DrakkarModel

@Suite("Codex's conversations")
struct CodexConversationTests {
    private static let id = "019b57a8-3c1d-7f02-9c55-0a4f7e1b2c3d"

    private static func value(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    private static func thread(_ told: [String: JSONValue] = [:]) -> CodexThread? {
        let usual: [String: JSONValue] = [
            "id": .string(id), "cwd": "/work/shop", "preview": "Fix the cart\nand test it", "createdAt": 100,
            "updatedAt": 160, "source": "cli", "ephemeral": false, "parentThreadId": .null,
            "gitInfo": ["branch": "develop"],
            "path": .string("/c/sessions/2026/12/26/rollout-2026-12-26T09-00-00-\(id).jsonl"),
        ]
        return CodexThread(.object(usual.merging(told) { $1 }))
    }

    private static func items(_ items: String, turn: String = #""status":"completed""#) throws -> [TranscriptItem] {
        let turns = try value("[{\(turn),\"items\":[\(items)]}]").arrayValue ?? []
        return CodexTranscript.items(ofTurns: turns)
    }

    @Test("A conversation is listed with what Codex tells, its message count unknown")
    func summary() throws {
        let summary = try #require(Self.thread()?.summary)
        #expect(summary.id == Self.id)
        #expect(summary.agent == .codex)
        #expect(summary.title == "Fix the cart and test it")
        #expect(summary.titleSource == .firstPrompt)
        #expect(summary.branch == "develop")
        #expect(summary.messageCount == nil)
        #expect(summary.startedAt == Date(timeIntervalSince1970: 100))
        #expect(summary.updatedAt == Date(timeIntervalSince1970: 160))
        #expect(!summary.isHeadless)
        #expect(CodexThread.id(ofFile: summary.transcript) == Self.id)
        #expect(Self.thread(["name": "Cart totals"])?.title == SessionTitle(text: "Cart totals", source: .generated))
        #expect(Self.thread(["source": "exec"])?.summary?.isHeadless == true)
    }

    @Test(
        "A thread without a prompt, a subagent's and one of Codex's own are no conversations",
        arguments: [
            ["preview": ""], ["parentThreadId": .string(id)], ["ephemeral": true], ["id": "--help"],
        ] as [[String: JSONValue]]
    )
    func notListed(told: [String: JSONValue]) {
        #expect(Self.thread(told) == nil)
    }

    @Test("A conversation whose file Codex does not tell, or tells of another, is not listed")
    func withoutFile() {
        #expect(Self.thread(["path": .null])?.summary == nil)
        #expect(Self.thread(["path": "/etc/passwd"])?.summary == nil)
    }

    @Test("Prompts, answers and attachments")
    func messages() throws {
        let items = try Self.items(
            """
            {"type":"userMessage","id":"1","startedAtMs":2000,"content":[{"type":"text","text":" Look \\n"},
            {"type":"localImage","path":"/tmp/a.png"},{"type":"skill","name":"lint","path":"/s"}]},
            {"type":"reasoning","id":"2","summary":[],"content":[]},
            {"type":"agentMessage","id":"3","text":"Done."},
            {"type":"contextCompaction","id":"4"},{"type":"somethingNew","id":"5"}
            """
        )
        #expect(
            items == [
                .prompt(text: "Look", date: Date(timeIntervalSince1970: 2)),
                .attachment(label: "[Image]", path: "/tmp/a.png"), .attachment(label: "lint"),
                .answer(markdown: "Done."),
                .notice(text: "Conversation compacted", isError: false),
            ]
        )
    }

    @Test("The answers to a question asked past the turn read as words, not as Codex's markup")
    func questionReply() throws {
        let items = try Self.items(
            #"""
            {"type":"userMessage","id":"1","content":[{"type":"text","text":"<send_user_message_question_reply>\n[{\"answer\":\"Archive\",\"question\":\"Old notes?\"}]\n</send_user_message_question_reply>"}]}
            """#
        )
        #expect(items == [.prompt(text: "Old notes? → Archive", date: nil)])
    }

    @Test func anAnswerPastTheTurnIsSpelledAsTheWindowDoes() {
        let answer = CodexQuestionReply.Answer(question: "Which color?", answer: "Red", call: "cd5bfe58a", place: 0)
        let message = #"""
            <send_user_message_question_reply>
            [{"answer":"Red","question":"Which color?","questionItemId":"[\"request_user_input_async\",\"cd5bfe58a\",0]"}]
            </send_user_message_question_reply>
            """#
        #expect(CodexQuestionReply([answer]).message == message)
        #expect(CodexQuestionReply(message)?.answers == [answer])
        #expect(CodexQuestionReply("Red") == nil)
    }

    @Test("Commands read as typed; one that only looks tells at what")
    func commands() throws {
        func command(_ id: String, _ line: String, _ actions: String, status: String = "completed") -> String {
            #"{"type":"commandExecution","id":"\#(id)","command":"/bin/zsh -lc \#(line)","status":"\#(status)","#
                + #""commandActions":[\#(actions)],"aggregatedOutput":"out\n","exitCode":0}"#
        }
        let items = try Self.items(
            [
                command(
                    "1",
                    "'cat a.swift'",
                    #"{"type":"read","command":"cat a.swift","name":"a.swift","path":"/w/a.swift"}"#
                ),
                command("2", "'rg cart'", #"{"type":"search","command":"rg cart","query":"cart","path":null}"#),
                command("3", #"\"git commit -m \\\"it's\\\"\""#, #"{"type":"unknown","command":"git commit"}"#),
                command("4", "'cat b'", #"{"type":"read","command":"cat b","name":"b","path":"b"}"#, status: "failed"),
                command("5", "'rm x'", #"{"type":"unknown","command":"rm x"}"#, status: "declined"),
            ].joined(separator: ",")
        )
        let calls = items.compactMap { item -> ToolCall? in
            if case .toolCall(let call) = item { call } else { nil }
        }
        #expect(calls.map(\.argument) == ["cat a.swift", "rg cart", #"git commit -m "it's""#, "cat b", "rm x"])
        #expect(calls.map(\.subject) == ["/w/a.swift", "cart", nil, "b", nil])
        #expect(calls.map(\.category) == [.read, .search, .command, .read, .command])
        #expect(calls.map(\.state) == [.succeeded, .succeeded, .succeeded, .failed, .rejected])
        #expect(calls.allSatisfy { $0.role == .shell })
        #expect(calls.first?.output == "out")
    }

    @Test("A patch shows every file it changed")
    func changes() throws {
        let items = try Self.items(
            """
            {"type":"fileChange","id":"p","status":"completed","changes":[
            {"path":"/w/new.txt","kind":{"type":"add"},"diff":"one\\ntwo\\n"},
            {"path":"/w/a.txt","kind":{"type":"update","move_path":null},"diff":"@@ -4,2 +4,2 @@\\n same\\n-old\\n+new\\n"},
            {"path":"/w/b.txt","kind":{"type":"delete"},"diff":"gone\\n"}]}
            """
        )
        #expect(items.count == 3)
        guard case .edit(let added) = items[0], case .edit(let updated) = items[1],
            case .toolCall(let deleted) = items[2]
        else { throw Missing() }
        #expect(added.createsFile && added.additions == 2 && added.displayName == "Write")
        #expect(updated.additions == 1 && updated.deletions == 1 && updated.id != added.id)
        #expect(updated.hunks.first?.lines.map(\.newNumber) == [4, nil, 5])
        #expect(deleted.displayName == "Delete" && deleted.argument == "/w/b.txt")
        #expect(deleted.role == .fileWrite && deleted.summary == "Deleted")
    }

    @Test("Tools are named as people read them")
    func tools() throws {
        let items = try Self.items(
            """
            {"type":"mcpToolCall","id":"1","server":"drakkar","tool":"backlog_add","status":"completed",
            "arguments":{"project":"shop","text":"Cart"},"result":{"content":[{"type":"text","text":"#7"}]}},
            {"type":"collabAgentToolCall","id":"2","tool":"spawnAgent","status":"completed","prompt":"Look around"},
            {"type":"plan","id":"3","text":"1. Go"}
            """
        )
        let calls = items.compactMap { item -> ToolCall? in if case .toolCall(let call) = item { call } else { nil } }
        #expect(calls.map(\.displayName) == ["drakkar › backlog_add", "Start subagent", "Proposed plan"])
        #expect(calls.map(\.argument) == ["Cart", "Look around", "1. Go"])
        #expect(calls.first?.output == "#7")
        #expect(calls.last?.role == .plan)
    }

    @Test("Codex's own tools read as words, whatever version of its subagents runs them")
    func titles() {
        #expect(CodexTools.shownTitle("apply_patch") == "Edit")
        #expect(CodexTools.shownTitle("spawn_agent") == "Start subagent")
        #expect(CodexTools.shownTitle("multi_agent_v1wait_agent") == "Wait for subagents")
        #expect(CodexTools.shownTitle("Bash") == "Bash")
        #expect(CodexTools.shownTitle("mcp__drakkar__backlog_add") == "drakkar › backlog_add")
        #expect(CodexTools.shownTitle("mcp__drakkar") == "mcp__drakkar")
    }

    @Test("A failed turn tells why; the last one without an end may still run, so it is not called interrupted")
    func ends() throws {
        let failed = try Self.items("", turn: #""status":"failed","error":{"message":"High demand"}"#)
        #expect(failed == [.notice(text: "High demand", isError: true)])
        #expect(try Self.items("", turn: #""status":"interrupted","completedAt":5"#) == [.interruption])
        #expect(try Self.items("", turn: #""status":"interrupted","completedAt":null"#).isEmpty)
        #expect(
            try Self.items("", turn: #""status":"completed","durationMs":1500"#)
                == [.turnEnd(took: .milliseconds(1500))]
        )
    }

    @Test(
        "A shell's own quoting is taken off",
        arguments: [
            ("/bin/zsh -lc 'git status'", "git status"),
            ("bash -c \"echo \\\"$HOME\\\" \\n\"", "echo \"$HOME\" \\n"),
            ("/bin/zsh -lc 'a'\"'\"'b'", "a'b"),
            ("/bin/zsh -lc ls", "ls"),
            ("git status", "git status"),
            ("/bin/zsh -lc 'open", "/bin/zsh -lc 'open"),
        ]
    )
    func shellLine(recorded: String, typed: String) {
        #expect(ShellLine.inner(of: recorded) == typed)
    }

    private struct Missing: Error {}
}

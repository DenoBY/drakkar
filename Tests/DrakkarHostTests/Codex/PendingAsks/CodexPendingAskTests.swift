import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

private let session = CodexHookSamples.session
private let subagent = "01a2b975-aa29-76e1-aac6-400e6895f666"
private let command = "item/commandExecution/requestApproval"
private let edits = "item/fileChange/requestApproval"
private let questions = "item/tool/requestUserInput"

/// As 0.180.0 sends it, but for the thread.
private func commandFields(_ line: String = "echo one") -> [String: JSONValue] {
    [
        "kind": "command", "turnId": "t1", "itemId": "exec-1", "startedAtMs": 1_798_407_826_045,
        "environmentId": "local", "reason": "First?", "command": .string("/bin/zsh -lc '\(line)'"), "cwd": "/p",
        "commandActions": [["type": "unknown", "command": .string(line)]],
        "proposedExecpolicyAmendment": ["echo", "one"],
        "availableDecisions": [
            "accept", ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["echo", "one"]]], "cancel",
        ],
    ]
}

private func question(_ id: String, _ text: String, _ labels: [String]) -> JSONValue {
    [
        "id": .string(id), "header": "Pick", "question": .string(text), "isOther": true, "isSecret": false,
        "options": .array(labels.map { ["label": .string($0), "description": "Hot"] }),
    ]
}

@Suite(.hangGuard)
struct CodexPendingAskTests {
    // MARK: - What Codex asks

    private func ask(_ method: String, _ fields: [String: JSONValue], changes: [JSONValue]? = nil) -> CodexAsk? {
        CodexAsk(method, .object(fields), in: "/p", changes: changes)
    }

    private func permission(_ ask: CodexAsk?) throws -> PendingAsk.Permission {
        guard case .permission(let permission) = try #require(ask).content else {
            throw FixtureError(description: "no permission")
        }
        return permission
    }

    @Test func aCommandIsAskedAsItsShellGotIt() throws {
        let asked = try #require(ask(command, commandFields("ls | wc")))
        #expect(
            try permission(asked)
                == PendingAsk.Permission(
                    tool: "Bash",
                    purpose: "First?",
                    subject: .command(PendingAsk.Text("ls | wc")),
                    suggestions: [
                        PendingAsk.Suggestion(
                            id: "1",
                            title: "Yes, and don't ask again for commands that start with `echo one`",
                            scope: "In all projects"
                        )
                    ]
                )
        )
        #expect(asked.offers == [.allow, .allowSuggested, .deny])
    }

    @Test(arguments: [
        ("/bin/bash -lc 'a b'", "a b"), ("/usr/bin/zsh -c 'a b'", "a b"), ("git status", "git status"),
        ("/tmp/notsh -lc 'a b'", "/tmp/notsh -lc 'a b'"), ("/bin/zsh -lc a 'b'", "/bin/zsh -lc a 'b'"),
        ("/bin/zsh -lc 'a\u{1B}[2K\u{200B}'", "a\u{241B}[2K\u{FFFD}"),
    ])
    func onlyTheSystemsOwnShellIsLeftOut(command line: String, shown: String) throws {
        let fields = commandFields().merging(["command": .string(line)]) { $1 }
        #expect(try permission(ask(command, fields)).subject == .command(PendingAsk.Text(shown)))
    }

    @Test(
        arguments: [
            (["cwd": "/usr"], "command: ls\ncwd: /usr"),
            (["environmentId": "far"], "command: ls\nenvironmentId: far"),
            (
                ["networkApprovalContext": ["host": "a.dev"]],
                "command: ls\nnetworkApprovalContext: {\"host\":\"a.dev\"}"
            ),
            (["notKnownYet": true], "command: ls\nnotKnownYet: true"),
        ] as [([String: JSONValue], String)]
    )
    func whatACommandAsksBesidesIsShown(_ more: [String: JSONValue], text: String) throws {
        let fields = commandFields("ls").merging(more) { $1 }
        #expect(try permission(ask(command, fields)).subject == .text(PendingAsk.Text(text)))
    }

    @Test(
        arguments: [
            (["git", "push it"], "commands that start with `git 'push it'`"),
            (["/bin/zsh", "-lc", "echo hi > a"], "`echo hi > a`"),
            (["/tmp/sh", "-lc", "a b"], "commands that start with `/tmp/sh -lc 'a b'`"),
        ] as [([JSONValue], String)]
    )
    func aRuleSaysWhatItAllows(_ rule: [JSONValue], title: String) {
        let value: JSONValue = ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": .array(rule)]]
        let shown = PendingAsk.Suggestion(
            id: "1",
            title: "Yes, and don't ask again for \(title)",
            scope: "In all projects"
        )
        #expect(CodexDecision(id: "1", value).shown == shown)
    }

    @Test func theAnswerIsADecisionOfCodexItself() throws {
        let asked = try #require(ask(command, commandFields()))
        #expect(asked.result(of: .allow) == ["decision": "accept"])
        #expect(asked.result(of: .deny) == ["decision": "cancel"])
        #expect(
            asked.result(of: .allowSuggested(id: "1"))
                == ["decision": ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["echo", "one"]]]]
        )
        #expect(asked.result(of: .allowSuggested(id: "2")) == nil)
        #expect(asked.result(of: .startPlan(mode: nil)) == nil)
    }

    @Test(
        arguments: [
            (["accept", "acceptForSession"], [.allow, .allowSuggested, .deny]),
            (["accept", ["applyNetworkPolicyAmendment": ["network_policy_amendment": [:]]]], [.allow, .deny]),
            (
                ["accept", ["acceptWithExecpolicyAmendment": ["execpolicy_amendment": ["a"], "x": 1]]], [.allow, .deny]
            ),
            (["cancel"], [.deny]),
        ] as [(JSONValue, [PendingAskAnswer.Kind])]
    )
    func onlyWhatCodexOffersInWordsIsOffered(_ decisions: JSONValue, offers: [PendingAskAnswer.Kind]) {
        #expect(ask(command, commandFields().merging(["availableDecisions": decisions]) { $1 })?.offers == offers)
    }

    private static let changes: [JSONValue] = [
        [
            "path": "/p/a.txt", "kind": ["type": "update", "move_path": .null],
            "diff":
                "@@ -9,3 +9,3 @@\n line 9\n-line 10\n+line ten\n line 11\n@@ -20,3 +20,2 @@\n line 20\n-line 21\n line 22\n",
        ],
        [
            "path": "/p/mv.txt", "kind": ["type": "update", "move_path": "/p/moved.txt"],
            "diff": "@@ -1,2 +1,2 @@\n one\n-two\n+2\n\n\nMoved to: /p/moved.txt",
        ],
        ["path": "/p/new.txt", "kind": ["type": "add"], "diff": "hello\nthere\n"],
        ["path": "/p/old.txt", "kind": ["type": "delete"], "diff": "bye\n"],
    ]

    @Test func everyFileOfAPatchIsShown() throws {
        let asked = ask(
            edits,
            ["itemId": "exec-1", "turnId": "t1", "startedAtMs": 1, "reason": .null],
            changes: Self.changes
        )
        guard case .edits(let shown) = try permission(asked).subject else {
            throw FixtureError(description: "no edits")
        }
        #expect(shown.files.map(\.path) == ["/p/a.txt", "/p/mv.txt", "/p/new.txt", "/p/old.txt"])
        #expect(shown.files.map(\.additions) == [1, 1, 2, 0] && shown.files.map(\.deletions) == [2, 1, 0, 1])
        #expect(shown.files.map(\.createsFile) == [false, false, true, false])
        #expect(
            shown.files.map { $0.hunks.map(\.header) } == [
                ["", ""], ["Move to /p/moved.txt", ""], [""], ["Delete the file", ""],
            ]
        )
        #expect(asked?.offers == [.allow, .allowSuggested, .deny])
        let kept = try #require(permission(asked).suggestions.first)
        #expect(
            kept == .init(id: "session", title: "Yes, and don't ask again for these files", scope: "For this session")
        )
        #expect(asked?.result(of: .allowSuggested(id: kept.id)) == ["decision": "acceptForSession"])
        #expect(asked?.result(of: .allowSuggested(id: "0")) == nil)
        #expect(
            asked?.result(of: .allow) == ["decision": "accept"] && asked?.result(of: .deny) == ["decision": "cancel"]
        )
    }

    @Test func aLongFileIsAskedWhole() throws {
        let content = (1...3000).map { "line \($0)\n" }.joined()
        let created: JSONValue = ["path": "/p/a", "kind": ["type": "add"], "diff": .string(content)]
        guard case .edits(let shown) = try permission(ask(edits, ["itemId": "exec-1"], changes: [created])).subject
        else {
            throw FixtureError(description: "no edits")
        }
        #expect(shown.files[0].hunks[0].lines.count == 3000)
    }

    struct Strange: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var method: String
        var fields: [String: JSONValue]
        var changes: [JSONValue]?
    }

    static let strange: [Strange] = [
        Strange(
            testDescription: "an unknown request",
            method: "item/permissions/requestApproval",
            fields: commandFields()
        ),
        Strange(testDescription: "no command", method: command, fields: ["itemId": "exec-1"]),
        Strange(
            testDescription: "input to a running command",
            method: command,
            fields: commandFields().merging(["kind": "writeStdin"]) { $1 }
        ),
        Strange(testDescription: "edits not told", method: edits, fields: ["itemId": "exec-1"]),
        Strange(
            testDescription: "leave for a whole folder",
            method: edits,
            fields: ["itemId": "exec-1", "grantRoot": "/"],
            changes: changes
        ),
        Strange(
            testDescription: "one change of several not understood",
            method: edits,
            fields: ["itemId": "exec-1"],
            changes: changes + [["path": "/p/b", "kind": ["type": "link"], "diff": "x"]]
        ),
        Strange(
            testDescription: "a diff not understood",
            method: edits,
            fields: ["itemId": "exec-1"],
            changes: [["path": "/p/b", "kind": ["type": "update"], "diff": "Binary files differ"]]
        ),
        Strange(
            testDescription: "a move told otherwise",
            method: edits,
            fields: ["itemId": "exec-1"],
            changes: [
                ["path": "/p/b", "kind": ["type": "update", "move_path": "/p/c"], "diff": "@@ -1 +1 @@\n-a\n+b\n"]
            ]
        ),
        Strange(
            testDescription: "a secret",
            method: questions,
            fields: ["questions": [["id": "a", "question": "Key?", "isSecret": true, "options": [["label": "A"]]]]]
        ),
        Strange(
            testDescription: "two questions of one id",
            method: questions,
            fields: ["questions": [question("a", "A?", ["x"]), question("a", "B?", ["x"])]]
        ),
        Strange(
            testDescription: "a question with more to it",
            method: questions,
            fields: ["questions": [["id": "a", "question": "A?", "options": [["label": "A"]], "danger": "rm"]]]
        ),
        Strange(
            testDescription: "leave for a tool of a server",
            method: questions,
            fields: ["questions": [question("mcp_tool_call_approval_1", "Allow?", ["Approve"])]]
        ),
    ]

    @Test(arguments: strange)
    func whatIsNotUnderstoodStaysInTheWindow(_ strange: Strange) {
        #expect(ask(strange.method, strange.fields, changes: strange.changes) == nil)
    }

    @Test func questionsAreAnsweredInTheWordsOfTheWindow() throws {
        let fields: [String: JSONValue] = [
            "itemId": "c1", "isBlocking": true, "autoResolutionMs": .null,
            "questions": [
                question("drink", "What to\u{200B} drink?", ["Coffee\u{200B}", "Tea"]),
                question("name", "Name?", ["Al"]),
            ],
        ]
        let asked = try #require(ask(questions, fields))
        guard case .questions(let shown) = asked.content else { throw FixtureError(description: "no questions") }
        #expect(shown[0].text == "What to\u{FFFD} drink?" && shown[0].options[0].title == "Coffee\u{FFFD}")
        #expect(shown.allSatisfy { $0.takesOwnText && !$0.takesSeveral } && asked.offers == [.replies])
        let replies = [PendingAskAnswer.Reply(options: [0]), PendingAskAnswer.Reply(text: " my own ")]
        #expect(
            asked.result(of: .replies(replies)) == [
                "answers": [
                    "drink": ["answers": ["Coffee\u{200B}"]],
                    "name": ["answers": ["None of the above", "user_note: my own"]],
                ]
            ]
        )
        #expect(asked.result(of: .replies([replies[0]])) == nil)
    }

    @Test(
        arguments: [
            (["id": "t1", "status": "completed", "items": [["type": "plan", "text": "# Do"]]], "# Do"),
            (["id": "t1", "status": "interrupted", "items": [["type": "plan", "text": "# Do"]]], nil),
            (["id": "t1", "status": "completed", "items": [["type": "agentMessage", "text": "# Do"]]], nil),
        ] as [(JSONValue, String?)]
    )
    func aPlanIsWhatACompletedTurnMadeAnItemOf(_ turn: JSONValue, text: String?) {
        #expect(CodexPlan(["data": [turn]])?.text == text)
    }

    // MARK: - A tab that asks

    @Test func aTabIsLeftAloneWhileNobodyAnswers() async throws {
        let tab = try CodexAskingTab(isAnswerable: false)
        tab.server.ask(command, 5, in: session, commandFields())
        tab.waits(session)
        await tab.hears()
        #expect(tab.server.connections == 0 && tab.told.appeared.isEmpty)
        tab.asks.setAnswerable(true)
        let ask = try await tab.ask()
        #expect(ask.seat == AgentSeat(pane: tab.pane, session: session) && ask.subagentID == nil)
        #expect(ask.receivedAt == Date(timeIntervalSince1970: 1_798_407_826.045))
        tab.asks.setAnswerable(false)
        #expect(await eventually { tab.server.openConnections == 0 })
        #expect(tab.server.results.isEmpty)
    }

    @Test func anAnswerIsTakenOnceTheServerSaysSo() async throws {
        let tab = try CodexAskingTab()
        tab.server.ask(command, 5, in: session, commandFields())
        tab.waits(session)
        let ask = try await tab.ask()
        #expect(await tab.give(.allow, to: ask))
        #expect(tab.server.results == [["decision": "accept"]])
        #expect(await eventually { tab.server.openConnections == 0 })
        #expect(await !tab.give(.allow, to: ask))
        #expect(tab.closed.isEmpty && tab.server.connections == 1)
        #expect(tab.server.calls.map(\.method) == ["initialize", "thread/resume"])
        let resumed = try #require(tab.server.calls(of: "thread/resume").first?.objectValue)
        #expect(Set(resumed.keys) == ["threadId", "excludeTurns", "initialTurnsPage"])
    }

    @Test func anAnswerTheServerSaysNothingToIsNotTaken() async throws {
        let tab = try CodexAskingTab()
        tab.server.goDeaf()
        tab.server.ask(command, 5, in: session, commandFields())
        tab.waits(session)
        let ask = try await tab.ask()
        async let taken = tab.give(.allow, to: ask)
        #expect(await eventually { !tab.server.results.isEmpty })
        tab.server.drop()
        #expect(await !taken)
    }

    @Test func anAnswerInTheWindowClosesTheAsk() async throws {
        let tab = try CodexAskingTab()
        tab.server.ask(command, 5, in: session, commandFields())
        tab.waits(session)
        let ask = try await tab.ask()
        tab.server.resolve(5)
        #expect(await eventually { tab.closed == [ask.id] })
        #expect(await !tab.give(.allow, to: ask))
        #expect(tab.server.results.isEmpty)
        tab.server.ask(command, 6, in: session, commandFields("ls"))
        tab.waits(session)
        #expect(try await tab.ask(1).id != ask.id)
    }

    @Test func asksOfASubagentAreAnsweredInAnyOrder() async throws {
        let tab = try CodexAskingTab()
        tab.server.ask(command, 5, in: subagent, commandFields("echo one"))
        tab.server.ask(command, 6, in: subagent, commandFields("echo two"))
        tab.waits(session, subagent: subagent)
        let (first, second) = (try await tab.ask(0), try await tab.ask(1))
        #expect([first, second].allSatisfy { $0.subagentID == subagent && $0.seat.session == session })
        #expect(![first, second].contains { $0.isHiddenInTerminal })
        #expect(await tab.give(.allow, to: second))
        #expect(tab.server.openConnections == 1)
        #expect(await tab.give(.deny, to: first))
        #expect(tab.server.results == [["decision": "accept"], ["decision": "cancel"]])
        #expect(await eventually { tab.server.openConnections == 0 })
    }

    @Test(arguments: [true, false])
    func theQueueOfADeniedTurnIsStartedOnceTheTurnIsOver(isDenied: Bool) async throws {
        let tab = try CodexAskingTab()
        tab.server.goDeaf()
        tab.server.ask(command, 5, in: session, commandFields("ls"))
        tab.waits(session)
        let ask = try await tab.ask()
        async let answered = tab.give(isDenied ? .deny : .allow, to: ask)
        #expect(await eventually { !tab.server.results.isEmpty })
        tab.server.resolve(5)
        #expect(await answered)
        tab.server.refuse("thread/queue/start", because: "thread already has an active or pending turn")
        let courier = try #require(tab.asks.courier(to: ask.seat))
        async let handed = courier.hand("Then this")
        #expect(await eventually { tab.server.calls(of: "thread/queue/start").count == 1 })
        if isDenied { tab.server.set(FakeCodexServer.idle, of: session) }
        #expect(await handed)
        #expect(tab.server.calls(of: "thread/queue/start").count == (isDenied ? 2 : 1))
        #expect(tab.queue.requests.map(\.arguments.last) == ["--message=Then this"])
    }

    // MARK: - What waits in its queue

    private func queue(of tab: CodexAskingTab) throws -> CodexHeldMessages {
        try #require(tab.asks.queue(at: AgentSeat(pane: tab.pane, session: session)))
    }

    private func steps(of tab: CodexAskingTab) -> [String] {
        tab.server.calls.map(\.method).filter { $0 == "turn/interrupt" || $0 == "thread/queue/start" }
    }

    @Test func theFirstOfTheQueueGoesOnInsteadOfTheTurn() async throws {
        let tab = try CodexAskingTab()
        tab.server.run(turn: "t1", of: session, holding: ["a", "b"])
        #expect(try await queue(of: tab).sendNow())
        #expect(tab.server.running == "turn of a" && tab.server.queued == ["b"])
        #expect(steps(of: tab) == ["thread/queue/start", "turn/interrupt", "thread/queue/start"])
        #expect(tab.server.calls(of: "turn/interrupt") == [["threadId": .string(session), "turnId": "t1"]])
        #expect(await eventually { tab.server.openConnections == 0 })
    }

    @Test func aTurnIsLeftAloneWhenNothingWaits() async throws {
        let tab = try CodexAskingTab()
        tab.server.run(turn: "t1", of: session, holding: [])
        #expect(try await !queue(of: tab).sendNow())
        #expect(tab.server.running == "t1" && steps(of: tab).isEmpty)
    }

    @Test func aQueueHeldWithNoTurnGoesOnWithoutAnInterruption() async throws {
        let tab = try CodexAskingTab()
        tab.server.run(turn: "t1", of: session, holding: ["a"])
        tab.server.rest(session)
        #expect(try await queue(of: tab).sendNow())
        #expect(tab.server.running == "turn of a" && steps(of: tab) == ["thread/queue/start"])
    }

    @Test(arguments: ["thread/queue/list", "thread/queue/start"])
    func aCodexWithoutTheCallKeepsItsTurnAndItsQueue(_ call: String) async throws {
        let tab = try CodexAskingTab()
        tab.server.run(turn: "t1", of: session, holding: ["a"])
        tab.server.refuse(call, because: "Invalid request: unknown variant `\(call)`, expected one of `initialize`")
        await #expect(throws: HostError.refused(.notSentNow)) { try await queue(of: tab).sendNow() }
        #expect(tab.server.running == "t1" && tab.server.queued == ["a"])
        #expect(tab.server.calls(of: "turn/interrupt").isEmpty)
    }

    @Test func aTurnThatCannotBeInterruptedKeepsTheQueue() async throws {
        let tab = try CodexAskingTab()
        tab.server.run(turn: "t1", of: session, holding: ["a"])
        tab.server.refuse("turn/interrupt", because: "expected active turn id t1 but found t2")
        await #expect(throws: HostError.refused(.notSentNow)) { try await queue(of: tab).sendNow() }
        #expect(tab.server.running == "t1" && tab.server.queued == ["a"])
        #expect(steps(of: tab) == ["thread/queue/start", "turn/interrupt"])
    }

    @Test func theQueueIsStartedOnceTheInterruptedTurnIsOver() async throws {
        let tab = try CodexAskingTab()
        tab.server.run(turn: "t1", of: session, holding: ["a"])
        let busy = "thread already has an active or pending turn"
        tab.server.refuse("thread/queue/start", because: busy, busy)
        #expect(try await queue(of: tab).sendNow())
        #expect(tab.server.running == "turn of a")
        #expect(steps(of: tab).count == 4)
    }

    @Test func theModelOfAChatIsOneCodexOffersWithAnEffortItKnows() async throws {
        let tab = try CodexAskingTab()
        let chat = try #require(tab.asks.modelOfChat(at: AgentSeat(pane: tab.pane, session: session)))
        await #expect(throws: HostError.refused(.modelNotOffered)) { try await chat.set("gone") }
        try await chat.set("gpt-6-sol")
        try await chat.set("gpt-5.5")
        #expect(
            tab.server.calls(of: "thread/settings/update") == [
                ["threadId": .string(session), "model": "gpt-6-sol"],
                ["threadId": .string(session), "model": "gpt-5.5", "effort": "medium"],
            ]
        )
        #expect(await eventually { tab.server.openConnections == 0 })
    }

    @Test(arguments: [session, subagent])
    func aDenialClosesWhatItsThreadAskedBesides(_ thread: String) async throws {
        let tab = try CodexAskingTab()
        tab.server.ask(command, 5, in: thread, commandFields("echo one"))
        tab.server.ask(command, 6, in: thread, commandFields("echo two"))
        tab.waits(session, subagent: thread == session ? nil : thread)
        let (first, second) = (try await tab.ask(0), try await tab.ask(1))
        #expect(await tab.give(.deny, to: first))
        #expect(await eventually { tab.closed == [second.id] && tab.server.openConnections == 0 })
        #expect(await !tab.give(.allow, to: second))
        #expect(tab.server.results == [["decision": "cancel"]])
    }

    @Test func aSubagentsRequestIsNotThatOfItsParent() {
        var asks = CodexThreadAsks(thread: session, seat: AgentSeat(pane: "pane-1", session: session))
        for (thread, count) in [(subagent, 0), (session, 1)] {
            let parameters = commandFields().merging(["threadId": .string(thread)]) { $1 }
            let steps = asks.take(["id": 5, "method": .string(command), "params": .object(parameters)], at: Date())
            #expect(steps.count == count)
        }
    }

    @Test func aThreadThatWentOnMeanwhileIsLeft() async throws {
        let tab = try CodexAskingTab()
        tab.waits(session)
        #expect(await eventually { tab.server.connections == 1 && tab.server.openConnections == 0 })
        #expect(tab.told.appeared.isEmpty)
    }

    @Test func aWaitThatBeganBeforeTheLastWasLeftIsHeardToo() async throws {
        let tab = try CodexAskingTab()
        tab.server.ask(command, 5, in: session, commandFields())
        tab.waits(session)
        _ = try await tab.ask()
        tab.waits(session)
        await tab.hears()
        tab.server.resolve(5)
        #expect(await eventually { tab.server.connections == 2 && tab.server.openConnections == 0 })
    }

    @Test func theEditsComeWithTheConversation() async throws {
        let tab = try CodexAskingTab()
        tab.server.hold(edits: Self.changes, as: "exec-1")
        tab.server.ask(edits, 5, in: session, ["itemId": "exec-1", "turnId": "t1", "startedAtMs": 1])
        tab.waits(session)
        #expect(try await tab.ask().title == "Codex wants to edit 4 files")
    }

    @Test func aConversationNotReadyOrLostIsAskedAgain() async throws {
        let tab = try CodexAskingTab()
        tab.server.refuse("thread/resume", because: "no rollout found for thread id \(session)")
        tab.server.ask(command, 5, in: session, commandFields())
        tab.waits(session)
        let first = try await tab.ask()
        #expect(tab.server.connections == 2)
        tab.server.drop()
        let second = try await tab.ask(1)
        #expect(tab.closed == [first.id])
        #expect(await tab.give(.allow, to: second))
    }

    // MARK: - Questions left in the window

    private static let left =
        [
            "turn_id": "t1", "tool_name": "request_user_input_async", "tool_use_id": "call_1",
            "tool_input": [
                "questions": [["title": "Which color?", "options": ["Red", "Green"]], ["title": "Name?"]]
            ],
        ] as [String: JSONValue]

    @Test func aQuestionLeftInTheWindowIsAnsweredInItsTurn() async throws {
        let tab = try CodexAskingTab(isAnswerable: false)
        try tab.hook("PostToolUse", Self.left)
        tab.asks.setAnswerable(true)
        let ask = try await tab.ask()
        #expect(ask.offers == [.replies])
        #expect(await tab.give(.replies([.init(options: [0]), .init(text: "Bob </x>")]), to: ask))
        let sent = try #require(tab.server.calls(of: "turn/steer").first)
        #expect(sent["threadId"]?.stringValue == session && sent["expectedTurnId"] == "t1")
        let message = try #require(sent["input"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(!message.contains("</x>"))
        #expect(
            CodexQuestionReply(message)?.answers == [
                .init(question: "Which color?", answer: "Red", call: "call_1", place: 0),
                .init(question: "Name?", answer: "Bob </x>", call: "call_1", place: 1),
            ]
        )
        #expect(tab.queue.requests.isEmpty)
    }

    @Test func onceItsTurnIsOverTheAnswerStartsTheNext() async throws {
        let tab = try CodexAskingTab()
        try tab.hook("PostToolUse", Self.left)
        let ask = try await tab.ask()
        tab.server.refuse("turn/steer", because: "no active turn to steer")
        #expect(await tab.give(.replies([.init(options: [1]), .init(text: "Bob")]), to: ask))
        let queued = try #require(tab.queue.requests.first?.arguments)
        #expect(queued.first == "queue" && queued.contains(session))
        #expect(queued.last?.contains("\"answer\":\"Green\"") == true)
    }

    struct Hook: Sendable {
        var name: String
        var fields: [String: JSONValue] = [:]
        var ends: Bool
    }

    @Test(arguments: [
        Hook(name: "UserPromptSubmit", fields: ["prompt": "Never mind"], ends: true),
        Hook(name: "UserPromptSubmit", fields: ["prompt": .string(reply(to: "call_1"))], ends: true),
        Hook(name: "UserPromptSubmit", fields: ["prompt": .string(reply(to: "call_2"))], ends: false),
        Hook(name: "Interrupt", ends: true), Hook(name: "SessionEnd", ends: true), Hook(name: "Stop", ends: false),
    ])
    func theHooksTellThatTheQuestionIsOver(_ hook: Hook) async throws {
        let tab = try CodexAskingTab()
        try tab.hook("PostToolUse", Self.left)
        let ask = try await tab.ask()
        try tab.hook(hook.name, hook.fields)
        #expect(try await tab.closedNow == (hook.ends ? [ask.id] : []))
    }

    private static func reply(to call: String) -> String {
        CodexQuestionReply([.init(question: "Which color?", answer: "Red", call: call, place: 0)]).message
    }

    // MARK: - Plans

    private func planned() async throws -> (CodexAskingTab, PendingAsk) {
        let tab = try CodexAskingTab()
        tab.server.end(turn: "t1", with: [["type": "plan", "text": "# Do it"]])
        tab.goes(.idle)
        let ask = try await tab.ask()
        #expect(ask.content == .plan(PendingAsk.Text("# Do it")) && ask.offers == [.startPlan, .changePlan])
        return (tab, ask)
    }

    @Test func aPlanIsStartedInTheDefaultModeWithTheUsersEffort() async throws {
        let (tab, ask) = try await planned()
        #expect(await tab.give(.startPlan(mode: nil), to: ask))
        let start = try #require(tab.server.calls(of: "turn/start").first?.objectValue)
        #expect(Set(start.keys) == ["threadId", "input", "collaborationMode"])
        #expect(start["input"]?.arrayValue?.first?["text"] == "Implement the plan.")
        #expect(
            start["collaborationMode"] == [
                "mode": "default",
                "settings": [
                    "model": "gpt-6-luna", "reasoning_effort": "high", "developer_instructions": .null,
                ],
            ]
        )
        tab.server.set(FakeCodexServer.active, of: session)
        #expect(await eventually { tab.server.openConnections == 0 })
    }

    @Test func aPlanTheConversationWentPastIsNotStarted() async throws {
        let (tab, ask) = try await planned()
        tab.server.end(turn: "t2", with: [["type": "plan", "text": "# Do another"]])
        #expect(await !tab.give(.startPlan(mode: nil), to: ask))
        #expect(tab.server.calls(of: "turn/start").isEmpty)
        tab.goes(.busy)
        #expect(await eventually { tab.closed == [ask.id] })
    }

    @Test func aPlanIsChangedByAMessage() async throws {
        let (tab, ask) = try await planned()
        #expect(await tab.give(.changePlan("Shorter"), to: ask))
        #expect(tab.queue.requests.first?.arguments.last == "--message=Shorter")
        try tab.hook("UserPromptSubmit", ["prompt": "Shorter"])
        #expect(try await tab.closedNow == [ask.id])
    }
}

import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

private let session = "1b6e0011-4c2d-4e8f-9a1b-2c3d4e5f6a7b"
private let otherSession = "1b6e0012-4c2d-4e8f-9a1b-2c3d4e5f6a7b"
private let bash: [String: JSONValue] = ["command": "make", "description": "Build it"]

private func hook(
    _ name: String,
    _ tool: String? = nil,
    _ input: [String: JSONValue]? = nil,
    subagent: String? = nil,
    in session: String = session,
    besides fields: [String: JSONValue] = [:]
) -> [UInt8] {
    var body = fields
    body["hook_event_name"] = .string(name)
    body["session_id"] = .string(session)
    body["cwd"] = "/p"
    body["tool_name"] = tool.map(JSONValue.string)
    body["tool_input"] = input.map(JSONValue.object)
    body["agent_id"] = subagent.map(JSONValue.string)
    return (try? JSONEncoder().encode(body)).map { [UInt8]($0) } ?? []
}

private func askRequest(
    _ tool: String = "Bash",
    _ input: [String: JSONValue] = bash,
    subagent: String? = nil,
    in session: String = session,
    suggestions: JSONValue? = nil
) -> HookRequest {
    let fields = suggestions.map { ["permission_suggestions": $0] } ?? [:]
    let body = hook("PermissionRequest", tool, input, subagent: subagent, in: session, besides: fields)
    return HookRequest(route: .ask, agent: .claude, agentID: "pane-1", body: body)
}

@Suite(.hangGuard)
struct ClaudePendingAskTests {
    private static let came = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - What the agent went past

    struct Passing: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var asker: String?
        var body: [UInt8]
        var after: TimeInterval = 1
        var ends: Bool
    }

    static let passings: [Passing] = [
        Passing(
            testDescription: "its call returned, with more in the input",
            body: hook("PostToolUse", "Bash", bash.merging(["timeout": 5]) { $1 }),
            ends: true
        ),
        Passing(testDescription: "its call failed", body: hook("PostToolUseFailure", "Bash", bash), ends: true),
        Passing(
            testDescription: "a call beside it returned",
            body: hook("PostToolUse", "Bash", ["command": "ls"]),
            ends: false
        ),
        Passing(testDescription: "another tool returned", body: hook("PostToolUse", "Agent", bash), ends: false),
        Passing(
            testDescription: "a subagent's call returned",
            body: hook("PostToolUse", "Bash", bash, subagent: "a1"),
            ends: false
        ),
        Passing(testDescription: "a call begins", body: hook("PreToolUse", "Bash", bash), ends: false),
        Passing(
            testDescription: "its own copy for the status",
            body: hook("PermissionRequest", "Bash", bash),
            ends: false
        ),
        Passing(
            testDescription: "an earlier call returned",
            body: hook("PostToolUse", "Bash", bash),
            after: -1,
            ends: false
        ),
        Passing(testDescription: "its turn ended", body: hook("Stop"), ends: true),
        Passing(testDescription: "its turn failed", body: hook("StopFailure"), ends: true),
        Passing(testDescription: "a subagent's turn ended", body: hook("SubagentStop", subagent: "a1"), ends: false),
        Passing(testDescription: "the user wrote", body: hook("UserPromptSubmit"), ends: true),
        Passing(testDescription: "the session ended", body: hook("SessionEnd"), ends: true),
        Passing(testDescription: "another session ended", body: hook("SessionEnd", in: otherSession), ends: false),
        Passing(
            testDescription: "the user wrote while a subagent asks",
            asker: "a1",
            body: hook("UserPromptSubmit"),
            ends: false
        ),
        Passing(
            testDescription: "the main turn ended while a subagent asks",
            asker: "a1",
            body: hook("Stop"),
            ends: false
        ),
        Passing(
            testDescription: "the subagent's turn ended",
            asker: "a1",
            body: hook("SubagentStop", subagent: "a1"),
            ends: true
        ),
        Passing(
            testDescription: "another subagent's turn ended",
            asker: "a1",
            body: hook("SubagentStop", subagent: "a2"),
            ends: false
        ),
        Passing(
            testDescription: "the subagent's call returned",
            asker: "a1",
            body: hook("PostToolUse", "Bash", bash, subagent: "a1"),
            ends: true
        ),
        Passing(
            testDescription: "the session ended while a subagent asks",
            asker: "a1",
            body: hook("SessionEnd"),
            ends: true
        ),
    ]

    private func read(_ body: [UInt8], by reader: inout ClaudeHookReader, at now: Date) throws {
        _ = reader.event(from: try ClaudeHookReader.parse(hook: body, agentID: "pane-1"), at: now)
    }

    /// Whether `id` was closed, told by which comes first: it or an ask closed on purpose.
    private func isClosed(_ id: PendingAsk.ID, by asks: ClaudePendingAsks) async throws -> Bool {
        let probe = try #require(await asks.read(askRequest(in: otherSession), receivedAt: Self.came + 100)).ask.id
        asks.forget(session: otherSession)
        var closed = asks.closed.makeAsyncIterator()
        while let next = await closed.next() {
            if next == id { return true }
            if next == probe { return false }
        }
        return false
    }

    @Test(arguments: passings)
    func theOtherHooksTellWhatTheAgentWentPast(_ passing: Passing) async throws {
        let asks = ClaudePendingAsks()
        var reader = ClaudeHookReader(asks: asks)
        let held = try #require(await asks.read(askRequest(subagent: passing.asker), receivedAt: Self.came))
        try read(passing.body, by: &reader, at: Self.came + passing.after)
        #expect(try await isClosed(held.ask.id, by: asks) == passing.ends)
    }

    @Test(arguments: passings.filter { $0.asker == nil })
    func anAskReadAfterWhatPassedItIsNotHeld(_ passing: Passing) async throws {
        let asks = ClaudePendingAsks()
        var reader = ClaudeHookReader(asks: asks)
        try read(passing.body, by: &reader, at: Self.came + passing.after)
        #expect((await asks.read(askRequest(), receivedAt: Self.came) == nil) == passing.ends)
    }

    @Test func aNewAskOfTheSameAgentEndsItsLast() async throws {
        let asks = ClaudePendingAsks()
        let main = try #require(await asks.read(askRequest(), receivedAt: Self.came)).ask.id
        let subagent = try #require(await asks.read(askRequest(subagent: "a1"), receivedAt: Self.came + 1)).ask.id
        let unknown = await asks.read(askRequest("NotATool"), receivedAt: Self.came + 2)
        #expect(unknown == nil)
        var closed = asks.closed.makeAsyncIterator()
        #expect(await closed.next() == main)
        #expect(await asks.read(askRequest(), receivedAt: Self.came + 1.5) == nil)
        #expect(try await !isClosed(subagent, by: asks))
    }

    struct Told: Sendable {
        var status: AgentPresence.Status
        var after: TimeInterval
        var processes = 1
    }

    @Test(arguments: [
        ([Told(status: .waiting, after: 1), Told(status: .busy, after: 2)], true),
        ([Told(status: .waiting, after: 1), Told(status: .idle, after: 2)], true),
        ([Told(status: .waiting, after: 1), Told(status: .waiting, after: 1)], false),
        ([Told(status: .waiting, after: 1), Told(status: .unknown, after: 2)], false),
        ([Told(status: .waiting, after: 1), Told(status: .busy, after: 2, processes: 2)], false),
        ([Told(status: .busy, after: 1), Told(status: .idle, after: 2)], false),
        ([Told(status: .waiting, after: -0.02), Told(status: .busy, after: 2)], true),
        ([Told(status: .waiting, after: -0.02), Told(status: .idle, after: 2)], true),
        ([Told(status: .waiting, after: -1), Told(status: .busy, after: -0.5)], false),
        ([Told(status: .waiting, after: -3), Told(status: .busy, after: 2)], false),
    ])
    func theRegistryEndsAMainAgentsAskOnceItsOwnWaitIsOver(_ told: [Told], ends: Bool) async throws {
        let asks = ClaudePendingAsks()
        let main = try #require(await asks.read(askRequest(), receivedAt: Self.came)).ask.id
        let subagent = try #require(await asks.read(askRequest(subagent: "a1"), receivedAt: Self.came)).ask.id
        for told in told {
            let presence = (0..<told.processes).map {
                AgentPresence(
                    pid: Int32($0 + 1),
                    sessionID: session,
                    status: told.status,
                    statusUpdatedAt: Self.came + told.after
                )
            }
            asks.note(running: presence)
        }
        asks.forget(session: otherSession)
        if ends {
            var closed = asks.closed.makeAsyncIterator()
            #expect(await closed.next() == main)
            #expect(try await !isClosed(subagent, by: asks))
        } else {
            #expect(try await !isClosed(main, by: asks))
        }
    }

    @Test func aWaitTheRegistryToldBeforeTheAskWasReadCounts() async throws {
        let asks = ClaudePendingAsks()
        func tell(_ status: AgentPresence.Status, after: TimeInterval) {
            asks.note(running: [
                AgentPresence(pid: 1, sessionID: session, status: status, statusUpdatedAt: Self.came + after)
            ])
        }
        tell(.waiting, after: -0.02)
        let held = try #require(await asks.read(askRequest(), receivedAt: Self.came)).ask.id
        tell(.idle, after: 2)
        #expect(try await isClosed(held, by: asks))
    }

    // MARK: - What it asks

    private func pending(_ tool: String, _ input: [String: JSONValue], suggestions: JSONValue? = nil) async
        -> PendingAsk?
    {
        await ClaudePendingAsks().read(askRequest(tool, input, suggestions: suggestions), receivedAt: Self.came)?.ask
    }

    private func subject(_ tool: String, _ input: [String: JSONValue]) async throws -> PendingAsk.Subject {
        guard case .permission(let permission) = try #require(await pending(tool, input)).content else {
            throw FixtureError(description: "\(tool) is no permission")
        }
        return permission.subject
    }

    private func shownEdit(_ tool: String, _ input: [String: JSONValue]) async throws -> FileEdit {
        guard case .edits(let edits) = try await subject(tool, input), edits.files.count == 1 else {
            throw FixtureError(description: "\(tool) is no edit")
        }
        return edits.files[0]
    }

    private func lines(_ edit: FileEdit) -> [String] {
        edit.hunks.flatMap(\.lines).map { line in
            "\(line.oldNumber ?? 0):\(line.newNumber ?? 0) \(line.kind.rawValue) \(line.text)"
        }
    }

    @Test func aCommandIsAskedWithWhatItIsFor() async throws {
        let request = askRequest("Bash", bash.merging(["run_in_background": true]) { $1 }, subagent: "a1")
        let ask = try #require(await ClaudePendingAsks().read(request, receivedAt: Self.came)).ask
        #expect(ask.seat == AgentSeat(pane: "pane-1", session: session))
        #expect(ask.subagentID == "a1" && ask.receivedAt == Self.came && ask.agent == .claude && !ask.isCut)
        #expect(ask.isHiddenInTerminal)
        #expect(await pending("Bash", bash)?.isHiddenInTerminal == false)
        #expect(ask.offers == [.allow, .allowSuggested, .deny, .denySaying])
        #expect(
            ask.content
                == .permission(
                    PendingAsk.Permission(
                        tool: "Bash",
                        purpose: "Build it",
                        subject: .command(PendingAsk.Text("make")),
                        suggestions: [Self.toAuto]
                    )
                )
        )
    }

    struct Input: Sendable {
        var tool: String
        var fields: [String: JSONValue]
        var text: String
    }

    static let shapeless = [
        Input(
            tool: "WebFetch",
            fields: ["url": "https://a.dev", "prompt": "Sum it up"],
            text: "prompt: Sum it up\nurl: https://a.dev"
        ),
        Input(tool: "mcp__box__run", fields: ["n": 2, "on": ["a"]], text: "n: 2\non: [\"a\"]"),
        Input(tool: "Read", fields: ["file_path": "/etc/hosts"], text: "/etc/hosts"),
        Input(
            tool: "Bash",
            fields: ["command": "ls\u{1B}[2K", "dangerouslyDisableSandbox": true],
            text: "command: ls\u{241B}[2K\ndangerouslyDisableSandbox: true"
        ),
        Input(
            tool: "Edit",
            fields: ["file_path": "/a", "old_string": "a", "new_string": "b", "mode": "x"],
            text: "file_path: /a\nmode: x\nnew_string: b\nold_string: a"
        ),
    ]

    @Test(arguments: shapeless)
    func whatHasNoShapeOfItsOwnTellsAllItsInput(_ input: Input) async throws {
        #expect(try await subject(input.tool, input.fields) == .text(PendingAsk.Text(input.text)))
    }

    @Test(
        arguments: [
            ("NotATool", ["command": "ls"]),
            ("ExitPlanMode", [:]),
            ("AskUserQuestion", ["questions": [["question": "A?"], ["question": "A?"]]]),
            ("AskUserQuestion", ["questions": [["question": "A?", "options": [["name": "x"]]]]]),
            ("AskUserQuestion", ["questions": "A?"]),
        ] as [(String, [String: JSONValue])]
    )
    func whatIsNotUnderstoodStaysInTheTerminal(tool: String, input: [String: JSONValue]) async {
        #expect(await pending(tool, input) == nil)
    }

    @Test func anotherHookAtTheRouteIsNoAsk() async {
        let request = HookRequest(
            route: .ask,
            agent: .claude,
            agentID: "pane-1",
            body: hook("PreToolUse", "Bash", bash)
        )
        #expect(await ClaudePendingAsks().read(request, receivedAt: Self.came) == nil)
    }

    @Test func editsAreShownInTheirFile() async throws {
        let temp = try TempFolder()
        let file = try temp.write("one\r\ntwo\r\nthree\r\n", to: "a.txt").path(percentEncoded: false)
        let one = try await shownEdit(
            "Edit",
            ["file_path": .string(file), "old_string": "two\nthree", "new_string": "2\nthree"]
        )
        #expect(lines(one) == ["1:1 context one", "2:0 removed two", "0:2 added 2", "3:3 context three"])
        #expect(one.path == file && one.additions == 1 && one.deletions == 1 && !one.createsFile)
        let several = try await shownEdit(
            "MultiEdit",
            [
                "file_path": .string(file),
                "edits": [
                    ["old_string": "one", "new_string": "1"],
                    ["old_string": "t", "new_string": "T", "replace_all": true],
                ],
            ]
        )
        #expect(several.additions == 3 && several.deletions == 3)
        let over = try await shownEdit("Write", ["file_path": .string(file), "content": "one\r\n"])
        #expect(over.deletions == 2 && over.additions == 0 && !over.createsFile)
        let created = try await shownEdit("Write", ["file_path": .string(file + ".new"), "content": "a\nb\n"])
        #expect(created.createsFile && lines(created) == ["0:1 added a", "0:2 added b"])
    }

    @Test func aCellIsShownWithWhatItReplaces() async throws {
        let temp = try TempFolder()
        let notebook = #"{"cells":[{"id":"c1","source":["a\n","b"]},{"source":"x"}]}"#
        let file = try temp.write(notebook, to: "a.ipynb").path(percentEncoded: false)
        let input: [String: JSONValue] = ["notebook_path": .string(file), "new_source": "a\nc", "cell_id": "c1"]
        let replaced = try await shownEdit("NotebookEdit", input)
        #expect(lines(replaced) == ["0:0 context a", "0:0 removed b", "0:0 added c"])
        #expect(replaced.hunks.map(\.header) == ["Replace cell c1"])
        let deleted = try await shownEdit(
            "NotebookEdit",
            input.merging(["cell_id": "cell-1", "edit_mode": "delete"]) { $1 }
        )
        #expect(lines(deleted) == ["0:0 removed x"])
        let retyped = try await shownEdit(
            "NotebookEdit",
            input.merging(["new_source": "a\nb", "cell_type": "markdown"]) { $1 }
        )
        #expect(retyped.hunks.map(\.header) == ["Replace markdown cell c1"] && lines(retyped).isEmpty)
        let inserted = try await shownEdit(
            "NotebookEdit",
            input.merging(["cell_type": "code", "edit_mode": "insert"]) { $1 }
        )
        #expect(inserted.additions == 2 && inserted.hunks.map(\.header) == ["New code cell after c1"])
        guard case .text = try await subject("NotebookEdit", input.merging(["cell_id": "gone"]) { $1 }) else {
            Issue.record("A cell that is not there is no edit of it")
            return
        }
    }

    enum Unread: CaseIterable, Sendable { case pipe, folder, large, notText, device }

    @Test(arguments: Unread.allCases)
    func aFileNotReadLeavesTheEditWithoutNumbers(_ unread: Unread) async throws {
        let temp = try TempFolder()
        var path = temp.url.appending(path: "file").path(percentEncoded: false)
        switch unread {
        case .pipe: #expect(mkfifo(path, 0o600) == 0)
        case .folder: path = temp.url.path(percentEncoded: false)
        case .large: try temp.write(String(repeating: "a\n", count: ClaudeAskedFile.limit / 2) + "a", to: "file")
        case .notText: try Data([0x61, 0xFF]).write(to: temp.url.appending(path: "file"))
        case .device: path = "/dev/zero"
        }
        #expect(await ClaudeAskedFile.read(path) == .unread)
        let edit = try await shownEdit(
            "Edit",
            ["file_path": .string(path), "old_string": "a", "new_string": "b", "replace_all": true]
        )
        #expect(lines(edit) == ["0:0 removed a", "0:0 added b"])
        #expect(edit.hunks.map(\.header) == ["Every match in the file"])
        let written = try await shownEdit("Write", ["file_path": .string(path), "content": "b"])
        #expect(written.hunks.map(\.header) == ["In place of the whole file"] && !written.createsFile)
        let emptied = try await shownEdit("Write", ["file_path": .string(path), "content": ""])
        #expect(emptied.hunks.map(\.header) == ["In place of the whole file"] && !emptied.createsFile)
    }

    @Test func aLinkToNoFileIsNoNewFile() async throws {
        let temp = try TempFolder()
        let link = temp.url.appending(path: "link").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/nowhere/file")
        let written = try await shownEdit("Write", ["file_path": .string(link), "content": "b"])
        #expect(written.hunks.map(\.header) == ["In place of the whole file"] && !written.createsFile)
    }

    // MARK: - Answers

    private func decision(
        _ answer: PendingAskAnswer,
        to tool: String = "Bash",
        _ input: [String: JSONValue] = bash,
        of subagent: String? = nil,
        suggestions: JSONValue? = nil
    ) async throws -> JSONValue? {
        let request = askRequest(tool, input, subagent: subagent, suggestions: suggestions)
        let hook = try #require(await ClaudePendingAsks().read(request, receivedAt: Self.came))
        #expect(hook.ask.takes(answer))
        let output = try JSONDecoder().decode(JSONValue.self, from: Data(hook.output(answer)))
        #expect(output.value(atPath: "hookSpecificOutput.hookEventName") == "PermissionRequest")
        return output.value(atPath: "hookSpecificOutput.decision")
    }

    @Test func aDenialEndsTheTurnOfTheAgentButOnlyTheCallOfASubagent() async throws {
        #expect(try await decision(.allow) == ["behavior": "allow"])
        #expect(try await decision(.allow, of: "sub-1") == ["behavior": "allow"])
        #expect(try await decision(.deny) == ["behavior": "deny", "interrupt": true])
        let words =
            "Permission for this tool use was denied. The tool use was rejected (eg. if it was a file edit, the"
            + " new_string was NOT written to the file). The user declined it."
        #expect(try await decision(.deny, of: "sub-1") == ["behavior": "deny", "message": .string(words)])
    }

    @Test(arguments: [nil, "sub-1"])
    func aDenialThatSaysWhatToDoLetsTheAgentGoOn(subagent: String?) async throws {
        #expect(
            try await decision(.denySaying("Use make"), of: subagent) == ["behavior": "deny", "message": "Use make"]
        )
    }

    struct Widened: Sendable {
        var tool = "Bash"
        var given: [JSONValue]
        var title: String?
        var placesGivenBack: [Int]?
    }

    private static func rules(_ rules: [(String, String?)], in place: String = "localSettings") -> JSONValue {
        let rules = rules.map { tool, content -> JSONValue in
            content.map { ["toolName": .string(tool), "ruleContent": .string($0)] } ?? ["toolName": .string(tool)]
        }
        return ["type": "addRules", "behavior": "allow", "destination": .string(place), "rules": .array(rules)]
    }

    private static func folders(_ folders: String...) -> JSONValue {
        ["type": "addDirectories", "directories": .array(folders.map(JSONValue.string)), "destination": "session"]
    }

    private static let acceptEdits: JSONValue = ["type": "setMode", "mode": "acceptEdits", "destination": "session"]
    private static let switched =
        "Yes, and switch to accept edits (auto-approve file edits and common file commands) for this session"

    private static let widenedInTheWindow = [
        Widened(
            given: [rules([("Bash", "git push *")])],
            title: "Yes, and don't ask again for: git push *"
        ),
        Widened(
            given: [rules([("Bash", "set -o noclobber"), ("Bash", #"echo "hi""#), ("Bash", "ls *")])],
            title: #"Yes, and don't ask again for set -o noclobber, "echo \"hi\"", and ls * commands in /p"#
        ),
        Widened(
            given: [rules([("Bash", "set -o noclobber"), ("Bash", "ls *"), ("Read", "//private/tmp/**")])],
            title: "Yes, and allow /private/tmp access and set -o noclobber and ls * commands"
        ),
        Widened(
            given: [rules([("Read", "//private/etc/**"), ("Bash", "git push *")])],
            title: "Yes, and allow access to /private/etc and git push * commands"
        ),
        Widened(
            given: [rules([("Read", "//private/etc/**")], in: "session")],
            title: "Yes, allow reading from /private/etc from this project"
        ),
        Widened(
            given: [folders("/tmp"), acceptEdits],
            title: "Yes, and always allow access to /tmp from this project",
            placesGivenBack: [0]
        ),
        Widened(tool: "Write", given: [acceptEdits], title: switched),
        Widened(
            tool: "Write",
            given: [acceptEdits, folders("/tmp", "/private/tmp")],
            title: switched + "; Yes, and always allow access to /tmp and /private/tmp for this session"
        ),
        Widened(
            tool: "Read",
            given: [
                rules([("Read", "//etc/**")], in: "session"), rules([("Read", "//private/etc/**")], in: "session"),
            ],
            title: "Yes, allow reading from /etc and /private/etc during this session"
        ),
        Widened(
            tool: "WebFetch",
            given: [rules([("WebFetch", "domain:a.dev")])],
            title: "Yes, and don't ask again for a.dev in this project"
        ),
        Widened(
            tool: "mcp__probe__touch",
            given: [rules([("mcp__probe__touch", nil)])],
            title: "Yes, and don't ask again for this tool in this project"
        ),
        Widened(
            given: [rules([("Bash", "ls *"), ("Bash", "pwd")], in: "userSettings")],
            title: "Yes, and don't ask again for ls * and pwd commands in all projects"
        ),
        Widened(
            given: [rules([("Read", "//**")], in: "userSettings")],
            title: "Yes, allow reading from / in all projects"
        ),
        Widened(tool: "mcp__probe__touch", given: [rules([("mcp__probe__wipe", nil)])]),
        Widened(given: [acceptEdits]),
        Widened(given: [rules([("Bash", "ls *")]), ["type": "somethingNew"]]),
        Widened(given: [rules([("Bash", "ls *")]), folders("/tmp")]),
        Widened(given: [rules([("Bash", "ls *")], in: "elsewhere")]),
        Widened(given: [["type": "addRules", "behavior": "deny", "destination": "session", "rules": []]]),
        Widened(tool: "Write", given: [["type": "setMode", "mode": "bypassPermissions", "destination": "session"]]),
        Widened(tool: "Write", given: [acceptEdits, rules([])]),
    ]

    @Test(arguments: widenedInTheWindow)
    func aWiderYesIsOneWordedAsInTheWindow(_ asked: Widened) async throws {
        let input: [String: JSONValue] =
            switch asked.tool {
            case "Bash": bash
            case "Write": ["file_path": "/p/a", "content": "x"]
            default: ["name": "x"]
            }
        let given = JSONValue.array(asked.given)
        let ask = try #require(await pending(asked.tool, input, suggestions: given))
        guard case .permission(let permission) = ask.content else { return }
        let wider = permission.suggestions.filter { $0.id != "auto" }
        #expect(wider.map(\.id) == asked.title.map { _ in ["0"] } ?? [] && wider.first?.title == asked.title)
        #expect(permission.suggestions.contains { $0.id == "auto" } == (asked.tool == "Bash"))
        guard asked.title != nil else { return }
        let updates = JSONValue.array(asked.placesGivenBack.map { $0.map { asked.given[$0] } } ?? asked.given)
        let answer = try await decision(.allowSuggested(id: "0"), to: asked.tool, input, suggestions: given)
        #expect(answer == ["behavior": "allow", "updatedPermissions": updates])
        let allowed = answer?["updatedPermissions"]?.arrayValue ?? []
        #expect(wider.first?.items == allowed.flatMap(Self.items))
        let scopes = [
            "session": "For this session", "localSettings": "In this project", "userSettings": "In all projects",
        ]
        #expect(wider.first?.scope == allowed.first?["destination"]?.stringValue.flatMap { scopes[$0] })
    }

    private static func items(allowedBy update: JSONValue) -> [String] {
        let modes = ["Accept edits (auto-approve file edits and common file commands)"]
        let folders = (update["directories"]?.arrayValue ?? []).compactMap(\.stringValue).map { "Access to \($0)" }
        let rules = (update["rules"]?.arrayValue ?? []).compactMap { rule -> String? in
            guard let content = rule["ruleContent"]?.stringValue else { return rule["toolName"]?.stringValue }
            guard rule["toolName"] == "Read" else { return content.replacing("domain:", with: "") }
            let folder = content.dropFirst().dropLast("/**".count)
            return "Reading from " + (folder.isEmpty ? "/" : folder)
        }
        return (update["mode"] == "acceptEdits" ? modes : []) + folders + rules
    }

    @Test func aScopeIsToldOnlyWhenItIsOneForAll() async throws {
        let given = JSONValue.array([
            Self.rules([("WebFetch", "domain:a.dev")], in: "userSettings"),
            Self.rules([("WebFetch", "domain:b.dev")], in: "session"),
        ])
        let ask = try #require(await pending("WebFetch", ["name": "x"], suggestions: given))
        guard case .permission(let permission) = ask.content else { return }
        #expect(permission.suggestions.map(\.items) == [["a.dev", "b.dev"]])
        #expect(permission.suggestions.map(\.scope) == [nil])
        #expect(permission.suggestions[0].title.contains("a.dev in all projects; Yes"))
    }

    private static let toAuto = PendingAsk.Suggestion(
        id: "auto",
        title: "Yes, and switch to auto mode"
    )

    @Test func autoModeIsOfferedForACommandOnlyWhereItIsNotOn() async throws {
        let ask = try #require(await pending("Bash", bash))
        guard case .permission(let permission) = ask.content else { return }
        #expect(
            permission.suggestions == [Self.toAuto]
        )
        #expect(ask.offers == [.allow, .allowSuggested, .deny, .denySaying])
        let toAuto: JSONValue = ["type": "setMode", "mode": "auto", "destination": "session"]
        #expect(
            try await decision(.allowSuggested(id: "auto"))
                == ["behavior": "allow", "updatedPermissions": [toAuto]]
        )
        #expect(ClaudeSuggestion.all([], for: "Bash", in: nil, mode: "auto").isEmpty)
    }

    @Test func questionsAreAnsweredByTheirOwnWords() async throws {
        let input: [String: JSONValue] = [
            "questions": [
                [
                    "question": "Drink?", "header": "Drink", "multiSelect": true,
                    "options": [["label": "milk", "description": "Cold"], ["label": "honey"], ["label": "tea"]],
                ],
                ["question": "Size?", "options": [["label": "big"]]],
            ]
        ]
        let ask = try #require(await pending("AskUserQuestion", input))
        #expect(ask.offers == [.replies])
        #expect(
            ask.content
                == .questions([
                    PendingAsk.Question(
                        header: "Drink",
                        text: "Drink?",
                        options: [
                            PendingAsk.Option(title: "milk", explanation: "Cold"), PendingAsk.Option(title: "honey"),
                            PendingAsk.Option(title: "tea"),
                        ],
                        takesSeveral: true,
                        takesOwnText: true
                    ),
                    PendingAsk.Question(text: "Size?", options: [PendingAsk.Option(title: "big")], takesOwnText: true),
                ])
        )
        let replies: [PendingAskAnswer.Reply] = [.init(options: [0, 1], text: " and salt "), .init(text: "small")]
        let answers: JSONValue = ["Drink?": "milk, honey, and salt", "Size?": "small"]
        #expect(
            try await decision(.replies(replies), to: "AskUserQuestion", input)
                == ["behavior": "allow", "updatedInput": .object(input.merging(["answers": answers]) { $1 })]
        )
    }

    @Test func aPlanStartsInTheModesClaudeCodesWindowOffers() async throws {
        let input: [String: JSONValue] = ["plan": "1. Do it", "planFilePath": "/p/plan.md"]
        #expect(await pending("ExitPlanMode", input)?.content == .plan(PendingAsk.Text("1. Do it")))
        #expect(await pending("ExitPlanMode", input)?.offers == [.startPlan, .changePlan])
        for (mode, told) in [
            (nil, ["default"]), ("manual", ["default"]), ("acceptEdits", ["acceptEdits"]),
            ("auto", ["acceptEdits", "auto"]), ("bypassPermissions", ["default"]), ("dontAsk", ["default"]),
        ] as [(String?, [String])] {
            let updates = told.map { mode -> JSONValue in
                ["type": "setMode", "mode": .string(mode), "destination": "session"]
            }
            #expect(
                try await decision(
                    .startPlan(mode: mode.map(AgentPermissionMode.Name.init(rawValue:))),
                    to: "ExitPlanMode",
                    input
                ) == ["behavior": "allow", "updatedInput": .object(input), "updatedPermissions": .array(updates)]
            )
        }
        #expect(
            try await decision(.changePlan("Add tests"), to: "ExitPlanMode", input)
                == ["behavior": "deny", "message": "Add tests"]
        )
        let allowing = input.merging(["allowedPrompts": [["tool": "Bash", "prompt": "run tests"]]]) { $1 }
        guard case .plan(let plan) = await pending("ExitPlanMode", allowing)?.content else { return }
        #expect(plan.text.contains("run tests"))
    }
}

#if DEBUG
    /// Claude Code's hooks as a machine's listener hands them to the engine.
    extension ClaudePendingAskTests {
        private struct Stand {
            let host: InProcessHost
            let responder: HostClient
            let claude: TempFolder

            init(answered: Bool = true) async throws {
                claude = try TempFolder()
                _ = try claude.folder("sessions")
                host = InProcessHost(claude: ClaudeFolders(root: claude.url))
                responder = HostClient(
                    identity: HostClient.Identity(
                        build: host.engine.identity.build,
                        client: ClientInfo(kind: .mac, id: "asks", name: "Asks"),
                        requiresExactBuild: true
                    )
                )
                _ = try await responder.connect(
                    over: await host.engine.connectInMemory(as: answered ? .responder : .window)
                )
                await tell(hook("SessionStart", besides: ["source": "startup"]))
            }

            func tell(_ body: [UInt8]) async {
                let request = HookRequest(route: .hook, agent: .claude, agentID: "pane-1", body: body)
                #expect(await host.engine.receiveHook(request).status == 200)
            }

            func ask(_ request: HookRequest = askRequest()) -> Task<HookAnswer, Never> {
                let engine = host.engine
                return Task { await engine.receiveHook(request) }
            }

            func pending() async throws -> [PendingAsk] {
                var deliveries = await responder.events([.pendingAsks]).makeAsyncIterator()
                guard case .snapshot(_, let snapshots) = try await deliveries.next() else { return [] }
                return try snapshots.first?.payload.decode([PendingAsk].self) ?? []
            }

            func answer(_ answer: PendingAskAnswer, to ask: PendingAsk) async throws -> PendingAskOutcome {
                try await responder.call(.agentAnswerAsk, PendingAskAnswerParams(id: ask.id, answer: answer))
            }
        }

        @Test func nobodyHoldsTheAgentWithoutOneWhoAnswers() async throws {
            let alone = try await Stand(answered: false)
            #expect(await alone.ask().value == .empty)
            let stand = try await Stand()
            #expect(await stand.ask(askRequest(in: otherSession)).value == .empty)
            var elsewhere = askRequest()
            elsewhere.agentID = "pane-2"
            #expect(await stand.ask(elsewhere).value == .empty)
            #expect(await stand.ask(askRequest("NotATool")).value == .empty)
        }

        @Test func anAnswerNeverReachesTheNextAsk() async throws {
            let stand = try await Stand()
            let first = stand.ask()
            #expect(await eventually { try await stand.pending().count == 1 })
            let old = try #require(try await stand.pending().first)
            // Answered in the terminal: Claude Code runs the first and asks the second.
            let second = stand.ask(askRequest("Bash", ["command": "ls"]))
            #expect(await first.value == .empty)
            #expect(await eventually { try await stand.pending().map(\.id) != [old.id] })
            await stand.tell(hook("PermissionRequest", "Bash", ["command": "ls"]))
            await stand.tell(hook("PostToolUse", "Bash", bash))
            #expect(try await stand.answer(.allow, to: old) == .alreadyAnswered)
            let new = try #require(try await stand.pending().first)
            async let outcome = stand.answer(.deny, to: new)
            let answer = await second.value
            answer.settle?(true)
            #expect(try await outcome == .accepted)
            #expect(String(bytes: answer.body, encoding: .utf8)?.contains("deny") == true)
        }

        #if canImport(DrakkarHostDarwin)
            @Test func theRegistryOnDiskEndsAnAsk() async throws {
                let stand = try await Stand()
                let held = stand.ask()
                #expect(await eventually { try await stand.pending().count == 1 })
                func register(_ status: String) throws {
                    let milliseconds = Int(Date().timeIntervalSince1970 * 1000)
                    let file =
                        #"{"pid":\#(getpid()),"sessionId":"\#(session)","status":"\#(status)","#
                        + #""statusUpdatedAt":\#(milliseconds)}"#
                    try stand.claude.write(file, to: "sessions/\(getpid()).json")
                }
                // The registry's stream keeps the last alone: both of its states have to be seen.
                #expect(
                    await eventually {
                        try register("waiting")
                        try await Task.sleep(for: .milliseconds(300))
                        try register("busy")
                        try await Task.sleep(for: .milliseconds(300))
                        return try await stand.pending().isEmpty
                    }
                )
                #expect(await held.value == .empty)
            }
        #endif
    }
#endif

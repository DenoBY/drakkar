import DrakkarCore
import Foundation
import Testing

/// A line file and the line it reads as.
private struct LineFixture: Sendable {
    var id: String
    var text: String
    var line: FlowLine

    init(_ id: String, _ text: String, _ line: FlowLine) {
        self.id = id
        self.text = text
        self.line = line
    }
}

/// One line file per kind.
private let fixtures: [LineFixture] = [
    LineFixture(
        "small-commits",
        """
        ---
        kind: rule
        title: Small commits
        enabled: true
        ---

        Commit after each step.
        Keep the message short.
        """,
        FlowLine(
            id: "small-commits",
            title: "Small commits",
            kind: .rule(text: "Commit after each step.\nKeep the message short.")
        )
    ),
    LineFixture(
        "migrations",
        """
        ---
        kind: rule-when-fits
        title: Migrations
        enabled: false
        when: The task changes the database schema
        ---

        Write a down migration too.
        """,
        FlowLine(
            id: "migrations",
            title: "Migrations",
            enabled: false,
            kind: .ruleWhenFits(when: "The task changes the database schema", text: "Write a down migration too.")
        )
    ),
    LineFixture(
        "tdd",
        """
        ---
        kind: skill
        title: Test first
        enabled: true
        name: test-first
        when: Writing new code
        ---

        # Test first

        1. Write a failing test.
        """,
        FlowLine(
            id: "tdd",
            title: "Test first",
            kind: .skill(
                FlowSkill(
                    name: "test-first",
                    when: "Writing new code",
                    body: "# Test first\n\n1. Write a failing test."
                )
            )
        )
    ),
    LineFixture(
        "reviewer",
        """
        ---
        kind: role
        title: Reviewer
        enabled: true
        call-it-for: Reviewing the diff before finishing
        model: sonnet
        access: read-only
        ---

        Read the diff and list real problems only.
        """,
        FlowLine(
            id: "reviewer",
            title: "Reviewer",
            kind: .role(
                FlowRole(
                    callItFor: "Reviewing the diff before finishing",
                    instructions: "Read the diff and list real problems only.",
                    model: .sonnet,
                    access: .readOnly
                )
            )
        )
    ),
    LineFixture(
        "reviewer-done",
        """
        ---
        kind: role-done
        title: Lint after review
        enabled: true
        role: reviewer
        time-limit: 30
        ---

        swiftlint lint --quiet
        """,
        FlowLine(
            id: "reviewer-done",
            title: "Lint after review",
            kind: .roleDone(FlowRoleDone(role: "reviewer", command: "swiftlint lint --quiet", timeLimit: .seconds(30)))
        )
    ),
    LineFixture(
        "git-status",
        """
        ---
        kind: message-command
        title: Git status
        enabled: true
        pending-approval: true
        time-limit: 120
        ---

        git status --short
        """,
        FlowLine(
            id: "git-status",
            title: "Git status",
            pendingApproval: true,
            kind: .messageCommand(FlowCommand(command: "git status --short"))
        )
    ),
    LineFixture(
        "format-on-edit",
        """
        ---
        kind: tool-check
        title: Format on edit
        enabled: true
        timing: after
        tools: Edit, Write
        action: command
        time-limit: 60
        ---

        swift format -i -r Sources
        """,
        FlowLine(
            id: "format-on-edit",
            title: "Format on edit",
            kind: .toolCheck(
                FlowToolCheck(
                    timing: .after,
                    tools: "Edit, Write",
                    action: .command("swift format -i -r Sources"),
                    timeLimit: .seconds(60)
                )
            )
        )
    ),
    LineFixture(
        "commit-reminder",
        """
        ---
        kind: tool-check
        title: Commit reminder
        enabled: true
        timing: before
        tools: Bash: git commit*
        action: reminder
        time-limit: 120
        ---

        Run the tests before committing.
        """,
        FlowLine(
            id: "commit-reminder",
            title: "Commit reminder",
            kind: .toolCheck(
                FlowToolCheck(
                    timing: .before,
                    tools: "Bash: git commit*",
                    action: .reminder("Run the tests before committing.")
                )
            )
        )
    ),
    LineFixture(
        "tests-pass",
        """
        ---
        kind: finish-check
        title: Tests pass
        enabled: true
        condition: files-changed
        action: command
        time-limit: 600
        ---

        swift test
        """,
        FlowLine(
            id: "tests-pass",
            title: "Tests pass",
            kind: .finishCheck(
                FlowFinishCheck(condition: .filesChanged, action: .command("swift test"), timeLimit: .seconds(600))
            )
        )
    ),
    LineFixture(
        "review-first",
        """
        ---
        kind: finish-check
        title: Review first
        enabled: true
        condition: always
        action: hand-to
        role: reviewer
        time-limit: 120
        ---

        Review the change.
        """,
        FlowLine(
            id: "review-first",
            title: "Review first",
            kind: .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "Review the change.")))
        )
    ),
    LineFixture(
        "summary",
        """
        ---
        kind: finish-check
        title: Summary
        enabled: true
        condition: always
        action: reminder
        time-limit: 120
        ---

        End with a one-line summary.
        """,
        FlowLine(
            id: "summary",
            title: "Summary",
            kind: .finishCheck(FlowFinishCheck(action: .reminder("End with a one-line summary.")))
        )
    ),
    LineFixture(
        "notify",
        """
        ---
        kind: raw-hook
        title: " Notify "
        enabled: true
        event: Notification
        matcher: ""
        ---

        {"type": "command", "command": "say done"}
        """,
        FlowLine(
            id: "notify",
            title: " Notify ",
            kind: .rawHook(
                FlowRawHook(event: "Notification", matcher: "", handler: #"{"type": "command", "command": "say done"}"#)
            )
        )
    ),
    LineFixture(
        "superpowers",
        """
        ---
        kind: plugin
        title: Superpowers
        enabled: true
        plugin: superpowers
        ---
        """,
        FlowLine(id: "superpowers", title: "Superpowers", kind: .plugin(name: "superpowers"))
    ),
]

@Suite("Flow files")
struct FlowFileTests {
    @Test("Each kind of line file reads as its line and writes back to the same text", arguments: fixtures.indices)
    func roundTrip(index: Int) throws {
        let fixture = fixtures[index]
        let line = try FlowFile.parseLine(fixture.text, id: fixture.id)
        #expect(line == fixture.line)
        #expect(FlowFile.serialize(fixture.line) == fixture.text + "\n")
    }

    @Test("Missing optional keys take their defaults; quotes, CRLF and blank header lines are read")
    func defaults() throws {
        let text = "---\r\nkind: role\r\n\r\ncall-it-for: \"  Anything  \"\r\n---\r\n\r\n\r\nDo it.\r\n\r\n"
        let line = try FlowFile.parseLine(text, id: "helper")
        #expect(line.title == "helper")
        #expect(line.enabled)
        #expect(!line.pendingApproval)
        #expect(line.kind == .role(FlowRole(callItFor: "  Anything  ", instructions: "Do it.")))
        #expect(try FlowFile.parseLine(FlowFile.serialize(line), id: "helper") == line)
    }

    @Test("Line breaks in a single-line field become spaces when written")
    func singleLineFields() throws {
        let line = FlowLine(id: "a", title: "Two\nlines", kind: .rule(text: ""))
        let text = FlowFile.serialize(line)
        #expect(text == "---\nkind: rule\ntitle: Two lines\nenabled: true\n---\n")
        #expect(try FlowFile.parseLine(text, id: "a").title == "Two lines")
    }

    @Test(
        "Broken files give an error naming the file and the problem",
        arguments: [
            ("---\nkind: role\ncall-it-for: x\nmodel: opuss\n---\n", #"reviewer.md: unknown model "opuss""#),
            ("kind: rule\n", "reviewer.md: must start with a --- header"),
            ("---\nkind: rule\n", "reviewer.md: the header has no closing ---"),
            ("---\nkind: rule\njust text\n---\n", #"reviewer.md: line 3 is not "key: value": just text"#),
            ("---\nkind: rule\nmodel: opus\n---\n", #"reviewer.md: unknown key "model" for kind rule"#),
            ("---\nkind: rule\ntitle: a\ntitle: b\n---\n", #"reviewer.md: "title" is set twice"#),
            ("---\ntitle: a\n---\n", #"reviewer.md: missing "kind""#),
            ("---\nkind: rules\n---\n", #"reviewer.md: unknown kind "rules""#),
            ("---\nkind: rule-when-fits\n---\n", #"reviewer.md: missing "when""#),
            ("---\nkind: rule\nenabled: yes\n---\n", #"reviewer.md: enabled must be true or false, not "yes""#),
            (
                "---\nkind: message-command\ntime-limit: 2m\n---\nls\n",
                #"reviewer.md: time limit "2m" is not a whole number of seconds from 1 to 3600"#
            ),
            (
                "---\nkind: role-done\nrole: Reviewer\n---\nls\n",
                #"reviewer.md: role "Reviewer" is not kebab-case, like my-name"#
            ),
            (
                "---\nkind: tool-check\ntiming: before\ntools: Bash\naction: hand-to\n---\n",
                #"reviewer.md: unknown action "hand-to""#
            ),
            ("---\nkind: finish-check\naction: hand-to\n---\n", #"reviewer.md: missing "role""#),
            (
                "---\nkind: finish-check\naction: command\nrole: reviewer\n---\nls\n",
                #"reviewer.md: "role" is only for action hand-to"#
            ),
            (
                "---\nkind: raw-hook\nevent: Stop\n---\n[1]\n",
                "reviewer.md: the text below the header is not a JSON object"
            ),
            ("---\nkind: plugin\nplugin: x\n---\nnotes\n", "reviewer.md: a plugin line takes no text below the header"),
        ]
    )
    func brokenLine(text: String, message: String) {
        #expect {
            try FlowFile.parseLine(text, id: "reviewer")
        } throws: { error in
            (error as? FlowFileError)?.description == message
        }
    }

    @Test("A line file that is not UTF-8 is an error")
    func notText() {
        #expect(throws: FlowFileError(file: "a.md", problem: .notText)) {
            try FlowFile.parseLine(Data([0xFF, 0xFE, 0xFD]), id: "a")
        }
    }

    @Test("flow.json round-trips; unknown keys are ignored and a missing order is empty")
    func manifest() throws {
        let manifest = FlowManifest(name: "Default", lines: ["reviewer", "tests-pass"])
        let data = FlowFile.serialize(manifest)
        #expect(
            String(bytes: data, encoding: .utf8)
                == "{\n  \"lines\" : [\n    \"reviewer\",\n    \"tests-pass\"\n  ],\n  \"name\" : \"Default\"\n}\n"
        )
        #expect(try FlowFile.parseManifest(data) == manifest)
        #expect(try FlowFile.parseManifest(Data(#"{"name": "Work", "future": 1}"#.utf8)) == FlowManifest(name: "Work"))
    }

    @Test(
        "A broken flow.json is an error naming the file",
        arguments: [
            ("{", "flow.json: not valid JSON"),
            ("[]", "flow.json: not a JSON object"),
            (#"{"lines": []}"#, #"flow.json: missing "name""#),
            (#"{"name": "a", "lines": [1]}"#, #"flow.json: "lines" is not a list of line names"#),
        ]
    )
    func brokenManifest(json: String, message: String) {
        #expect {
            try FlowFile.parseManifest(Data(json.utf8))
        } throws: { error in
            (error as? FlowFileError)?.description == message
        }
    }

    @Test("A flow keeps the manifest's order, skips ids without a file and puts unlisted lines last by id")
    func order() {
        let lines = ["c", "a", "b", "d"].map { FlowLine(id: $0, title: $0, kind: .rule(text: "")) }
        let flow = Flow(
            slug: "work",
            manifest: FlowManifest(name: "Work", lines: ["b", "gone", "c", "b"]),
            lines: lines
        )
        #expect(flow.lines.map(\.id) == ["b", "c", "a", "d"])
        #expect(flow.manifest == FlowManifest(name: "Work", lines: ["b", "c", "a", "d"]))
    }
}

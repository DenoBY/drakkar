import DrakkarModel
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
        time-limit: 120
        ---

        git status --short
        """,
        FlowLine(
            id: "git-status",
            title: "Git status",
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
        "no-comments",
        """
        ---
        kind: tool-check
        title: No comments
        enabled: true
        timing: before
        tools: Edit, Write
        action: command
        time-limit: 30
        block: once
        ---

        #!/usr/bin/python3 -I
        print("A new comment")
        """,
        FlowLine(
            id: "no-comments",
            title: "No comments",
            kind: .toolCheck(
                FlowToolCheck(
                    timing: .before,
                    tools: "Edit, Write",
                    action: .command("#!/usr/bin/python3 -I\nprint(\"A new comment\")"),
                    timeLimit: .seconds(30),
                    blocking: .once
                )
            )
        )
    ),
    LineFixture(
        "lint-once",
        """
        ---
        kind: finish-check
        title: Lint once
        enabled: true
        condition: always
        action: reminder
        time-limit: 120
        block: once
        ---

        Run the linter.
        """,
        FlowLine(
            id: "lint-once",
            title: "Lint once",
            kind: .finishCheck(FlowFinishCheck(action: .reminder("Run the linter."), blocking: .once))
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
        let line = try FlowFile.parseLine(fixture.text, id: fixture.id, reserved: reservedFlowNames)
        #expect(line == fixture.line)
        #expect(FlowFile.serialize(fixture.line) == fixture.text + "\n")
    }

    @Test("Missing optional keys take their defaults; quotes, CRLF and blank header lines are read")
    func defaults() throws {
        let text = "---\r\nkind: role\r\n\r\ncall-it-for: \"  Anything  \"\r\n---\r\n\r\n\r\nDo it.\r\n\r\n"
        let line = try FlowFile.parseLine(text, id: "helper", reserved: reservedFlowNames)
        #expect(line.title == "helper")
        #expect(line.enabled)
        #expect(line.kind == .role(FlowRole(callItFor: "  Anything  ", instructions: "Do it.")))
        #expect(try FlowFile.parseLine(FlowFile.serialize(line), id: "helper", reserved: reservedFlowNames) == line)
    }

    @Test("Line breaks in a single-line field become spaces when written")
    func singleLineFields() throws {
        let line = FlowLine(id: "a", title: "Two\nlines", kind: .rule(text: ""))
        let text = FlowFile.serialize(line)
        #expect(text == "---\nkind: rule\ntitle: Two lines\nenabled: true\n---\n")
        #expect(try FlowFile.parseLine(text, id: "a", reserved: reservedFlowNames).title == "Two lines")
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
                "---\nkind: tool-check\ntiming: before\ntools: Edit\naction: command\nblock: twice\n---\nls\n",
                #"reviewer.md: unknown block "twice""#
            ),
            (
                "---\nkind: message-command\nblock: once\n---\nls\n",
                #"reviewer.md: unknown key "block" for kind message-command"#
            ),
            (
                "---\nkind: finish-check\naction: command\nrole: reviewer\n---\nls\n",
                #"reviewer.md: "role" is only for action hand-to"#
            ),
            (
                "---\nkind: raw-hook\nevent: Stop\n---\n[1]\n",
                "reviewer.md: the text below the header is not a JSON object"
            ),
            ("---\nkind: plugin\nplugin: x\n---\nnotes\n", "reviewer.md: a plugin line takes no text below the header"),
            ("---\nkind: rule\nset: My Set\n---\n", #"reviewer.md: set "My Set" is not kebab-case, like my-name"#),
            ("---\nkind: plugin\nplugin: x\nset: review\n---\n", #"reviewer.md: a plugin line takes no "set""#),
            (
                "---\nkind: role-done\nrole: reviewer\nset: review\n---\nls\n",
                #"reviewer.md: a role-done line is in its role's set, so it takes no "set""#
            ),
        ]
    )
    func brokenLine(text: String, message: String) {
        #expect {
            try FlowFile.parseLine(text, id: "reviewer", reserved: reservedFlowNames)
        } throws: { error in
            (error as? FlowFileError)?.description == message
        }
    }

    @Test("A line file that is not UTF-8 is an error")
    func notText() {
        #expect(throws: FlowFileError(file: "a.md", problem: .notText)) {
            try FlowFile.parseLine(Data([0xFF, 0xFE, 0xFD]), id: "a", reserved: reservedFlowNames)
        }
    }

    @Test("flow.json round-trips; unknown keys are kept for writing back and a missing order is empty")
    func manifest() throws {
        let manifest = FlowManifest(name: "Default", lines: ["reviewer", "tests-pass"])
        let data = FlowFile.serialize(manifest)
        #expect(
            String(bytes: data, encoding: .utf8)
                == "{\n  \"lines\" : [\n    \"reviewer\",\n    \"tests-pass\"\n  ],\n  \"name\" : \"Default\"\n}\n"
        )
        #expect(try FlowFile.parseManifest(data, reserved: reservedFlowNames) == manifest)
        let newerFile = Data(#"{"name": "Work", "future": 1}"#.utf8)
        let newer = try FlowFile.parseManifest(newerFile, reserved: reservedFlowNames)
        #expect(newer.name == "Work" && newer.lines.isEmpty && newer.sets.isEmpty)
        var renamed = newer
        renamed.name = "Play"
        let written = try JSONDecoder().decode(JSONValue.self, from: FlowFile.serialize(renamed))
        #expect(written == ["name": "Play", "lines": [], "future": 1])
    }

    @Test(
        "A broken flow.json is an error naming the file",
        arguments: [
            ("{", "flow.json: not valid JSON"),
            ("[]", "flow.json: not a JSON object"),
            (#"{"lines": []}"#, #"flow.json: missing "name""#),
            (#"{"name": "a", "lines": [1]}"#, #"flow.json: "lines" is not a list of line names"#),
            ("5", "flow.json: not valid JSON"),
            (#""Work""#, "flow.json: not valid JSON"),
        ]
    )
    func brokenManifest(json: String, message: String) {
        #expect {
            try FlowFile.parseManifest(Data(json.utf8), reserved: reservedFlowNames)
        } throws: { error in
            (error as? FlowFileError)?.description == message
        }
    }

    @Test("A set is on or off only by true or false: 1, 0, \"true\" and null leave it out")
    func setEnabledIsBoolean() throws {
        let json = #"""
            {"name": "Work", "sets": [
                {"id": "on", "name": "On", "enabled": true}, {"id": "off", "name": "Off", "enabled": false},
                {"id": "one", "name": "One", "enabled": 1}, {"id": "zero", "name": "Zero", "enabled": 0},
                {"id": "text", "name": "Text", "enabled": "true"}, {"id": "none", "name": "None", "enabled": null}
            ]}
            """#
        var skipped: [FlowFileError] = []
        let manifest = try FlowFile.parseManifest(Data(json.utf8), skipped: &skipped, reserved: reservedFlowNames)
        #expect(manifest.sets.map(\.id) == ["on", "off"])
        #expect(manifest.sets.map(\.enabled) == [true, false])
        #expect(
            skipped.map(\.description)
                == ["one", "zero", "text", "none"].map {
                    "flow.json: set \"\($0)\": \"enabled\" must be true or false"
                }
        )
    }

    @Test("A line's set is written after enabled, only when it has one, and reads back")
    func lineSet() throws {
        let line = FlowLine(id: "a", title: "A", enabled: false, set: "review", kind: .rule(text: "Text."))
        let text = FlowFile.serialize(line)
        #expect(text == "---\nkind: rule\ntitle: A\nenabled: false\nset: review\n---\n\nText.\n")
        #expect(try FlowFile.parseLine(text, id: "a", reserved: reservedFlowNames) == line)
        var outside = line
        outside.set = nil
        #expect(!FlowFile.serialize(outside).contains("set:"))
    }

    @Test("A line's About is written after set, only when it has one, reads back on any kind, and empty is none")
    func lineAbout() throws {
        let line = FlowLine(
            id: "a",
            title: "A",
            set: "review",
            about: "Keeps replies short",
            kind: .rule(text: "Text.")
        )
        let text = FlowFile.serialize(line)
        #expect(
            text == "---\nkind: rule\ntitle: A\nenabled: true\nset: review\nabout: Keeps replies short\n---\n\nText.\n"
        )
        #expect(try FlowFile.parseLine(text, id: "a", reserved: reservedFlowNames) == line)
        let plugin = try FlowFile.parseLine(
            "---\nkind: plugin\nplugin: x\nabout: Team rules\n---\n",
            id: "x",
            reserved: reservedFlowNames
        )
        #expect(plugin.about == "Team rules")
        #expect(
            try FlowFile.parseLine("---\nkind: rule\nabout: \"\"\n---\nText.\n", id: "a", reserved: reservedFlowNames)
                .about.isEmpty
        )
        var none = line
        none.about = ""
        #expect(!FlowFile.serialize(none).contains("about"))
    }

    @Test("flow.json keeps its sets in order; a flow without sets writes no sets key")
    func manifestSets() throws {
        let manifest = FlowManifest(
            name: "Default",
            lines: ["reviewer"],
            sets: [
                FlowSet(id: "review", name: "Review", about: "Review before finishing", enabled: false),
                FlowSet(id: "planning", name: "Planning"),
            ]
        )
        let data = FlowFile.serialize(manifest)
        let expected = """
            {
              "lines" : [
                "reviewer"
              ],
              "name" : "Default",
              "sets" : [
                {
                  "about" : "Review before finishing",
                  "enabled" : false,
                  "id" : "review",
                  "name" : "Review"
                },
                {
                  "about" : "",
                  "enabled" : true,
                  "id" : "planning",
                  "name" : "Planning"
                }
              ]
            }

            """
        #expect(String(bytes: data, encoding: .utf8) == expected)
        #expect(try FlowFile.parseManifest(data, reserved: reservedFlowNames) == manifest)
        let plain = FlowManifest(name: "Default", lines: ["reviewer"])
        #expect(!(String(bytes: FlowFile.serialize(plain), encoding: .utf8) ?? "").contains("sets"))
        let defaults = #"{"name": "W", "sets": [{"id": "a", "name": "A"}]}"#
        #expect(
            try FlowFile.parseManifest(Data(defaults.utf8), reserved: reservedFlowNames).sets == [
                FlowSet(id: "a", name: "A")
            ]
        )
    }

    @Test("A set flow.json cannot read is left out and reported; the first of two with one id is kept")
    func badSets() throws {
        let json = """
            {"name": "W", "sets": [
              {"id": "ok", "name": "Ok"},
              {"name": "No id"},
              {"id": "no-name"},
              {"id": "Bad Id", "name": "Bad"},
              {"id": "ok", "name": "Again"},
              {"id": "flag", "name": "Flag", "enabled": 1},
              {"id": "about", "name": "About", "about": 2},
              "text",
              {"id": "off", "name": "Off", "enabled": false}
            ]}
            """
        var skipped: [FlowFileError] = []
        let manifest = try FlowFile.parseManifest(Data(json.utf8), skipped: &skipped, reserved: reservedFlowNames)
        #expect(manifest.sets == [FlowSet(id: "ok", name: "Ok"), FlowSet(id: "off", name: "Off", enabled: false)])
        #expect(
            skipped.map(\.description) == [
                #"flow.json: set 2 has no "id""#,
                #"flow.json: set "no-name" has no "name""#,
                #"flow.json: set id "Bad Id" is not kebab-case, like my-set"#,
                #"flow.json: set "ok" is listed twice; the first one is used"#,
                #"flow.json: set "flag": "enabled" must be true or false"#,
                #"flow.json: set "about": "about" is not text"#,
                "flow.json: set 8 is not a JSON object",
            ]
        )
        #expect(throws: FlowFileError(file: "flow.json", problem: .invalidManifest(#""sets" is not a list of sets"#))) {
            try FlowFile.parseManifest(Data(#"{"name": "W", "sets": {}}"#.utf8), reserved: reservedFlowNames)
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

        let sets = [FlowSet(id: "review", name: "Review", enabled: false)]
        let withSets = Flow(slug: "work", manifest: FlowManifest(name: "Work", sets: sets), lines: lines)
        #expect(withSets.sets == sets)
        #expect(withSets.manifest.sets == sets)
    }
}

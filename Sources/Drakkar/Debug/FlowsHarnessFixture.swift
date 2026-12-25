#if DEBUG
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation

/// Sample flows for Settings › Flows, written as files.
///
/// Mine (the default, its swift test waiting for Allow), Strict review with every kind of line, a
/// Swift set of two lines, a plan check before approving a plan that came over off, its swift test waiting for Allow
/// too, and Fast. Some lines have an About, some do not.
enum FlowsHarnessFixture {
    static let releaseNotes = "skills/release-notes"
    static let worker = "claude/agents/worker.md"
    static let tests = "claude/hooks/tests"
    static let planGate = "claude/hooks/plan-gate"
    static let preCompact = "claude/hooks/precompact"
    static let swiftStyle = "skills/swift"
    static let format = "claude/hooks/format"

    private static let flows = [
        Flow(slug: "mine", name: "Mine", lines: [context, plan, workerLine, reviewer, testsLine]),
        Flow(
            slug: "strict-review",
            name: "Strict review",
            lines: [
                context, plan,
                hook(
                    "status",
                    "Add git status to each message",
                    about: "Tells claude which files are changed",
                    at: "UserPromptSubmit",
                    command: "git status --short"
                ),
                skill(
                    "swift",
                    "Swift style",
                    group: "swift",
                    when: "Writing or reviewing Swift code",
                    "Structured concurrency only, no DispatchQueue. Comments say why, not what."
                ),
                skill(
                    "release-notes",
                    "release-notes",
                    when: "Writing release notes from the git log",
                    "Group by type.",
                    files: [
                        file("scripts/collect.sh", "#!/bin/sh\ngit log --oneline \"$1..HEAD\"\n"),
                        file("template.md", "## Features\n\n## Fixes\n"),
                    ]
                ),
                workerLine, reviewer, testsLine,
                hook(
                    "format",
                    "After each edit: swift format",
                    group: "swift",
                    about: "Formats the edited file",
                    at: "PostToolUse",
                    matcher: "Edit|Write",
                    command: #"sh "${CLAUDE_PLUGIN_ROOT}/hooks/format/format.sh""#,
                    files: [file("format.sh", "#!/bin/sh\nswift format -i \"$(jq -r .tool_input.file_path)\"\n")]
                ),
                hook(
                    "plan-gate",
                    "Plan check before approval",
                    enabled: false,
                    about: "Stops a long plan without its tasks and critic",
                    at: "PreToolUse",
                    matcher: "ExitPlanMode",
                    command: #"sh "${CLAUDE_PLUGIN_ROOT}/hooks/plan-gate/check.sh""#,
                    files: [
                        file(
                            "check.sh",
                            "#!/bin/sh\njq -r '.tool_input.plan' | grep -q '## Critic' ||\n"
                                + "    { echo 'The plan has no critic.' >&2; exit 2; }\n"
                        )
                    ],
                    lost: .blockOnce
                ),
                hook(
                    "precompact",
                    "Save notes before compaction",
                    at: "PreCompact",
                    matcher: "auto",
                    command: "./scripts/save-notes.sh"
                ),
            ],
            groups: [
                FlowGroup(id: "swift", name: "Swift", about: "How Swift is written here, and formatted after each edit")
            ]
        ),
        Flow(slug: "fast", name: "Fast", lines: [plan]),
    ]

    static func write(into folder: URL) {
        for flow in flows { write(flow, into: folder) }
    }

    static func write(_ flow: Flow, into folder: URL) {
        let directory = folder.appending(path: flow.slug, directoryHint: .isDirectory)
        write(FlowFile.serialize(flow.manifest), to: directory.appending(path: FlowFile.manifestName))
        for line in flow.lines {
            write(Data(line.text.utf8), to: directory.appending(path: line.place.mainPath))
            for file in line.files {
                write(file.data, to: directory.appending(path: line.id).appending(path: file.path), file.executable)
            }
        }
    }

    private static func write(_ data: Data, to file: URL, _ executable: Bool = false) {
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        manager.createFile(
            atPath: file.path(percentEncoded: false),
            contents: data,
            attributes: [.posixPermissions: executable ? 0o755 : 0o644]
        )
    }

    /// Allows every line but the swift tests, which claude added; puts drakkar on Strict review.
    @MainActor
    static func settle(_ store: AppStore, projects: URL) async {
        for flow in store.flows.flows {
            for line in flow.lines where line.id != tests {
                try? await store.flows.approveLine(line.id, in: flow.slug, as: line)
            }
            guard let waiting = flow.line(tests) else { continue }
            try? await store.flows.saveLine(waiting, in: flow.slug, approvedByUser: false, changedBy: .agent(.claude))
        }
        store.flows.setFlow(
            "strict-review",
            forProject: projects.appending(path: "drakkar", directoryHint: .isDirectory)
        )
    }

    // MARK: - Lines

    private static let context = FlowLine(
        FlowPlace(kind: .rule, name: "ctx"),
        title: "Keep the main context clean",
        text: "Hand searching, reading and edits to the Worker and keep only its short report here. "
            + "One-line fixes you may do yourself.\n"
    )
    private static let plan = FlowLine(
        FlowPlace(kind: .rule, name: "plan"),
        title: "Plan before big changes",
        text: "If a change touches more than three files, write a short plan first and wait for my OK.\n"
    )
    private static let workerLine = FlowLine(
        FlowPlace(agent: .claude, kind: .subagent, name: "worker"),
        title: "Worker",
        text: "---\nname: worker\ndescription: A task that needs searching, reading many files, edits or tests\n---\n\n"
            + "Do the task you are given. Reply with a short report: what changed, where, what is left.\n"
    )
    private static let reviewer = FlowLine(
        FlowPlace(agent: .claude, kind: .subagent, name: "reviewer"),
        title: "Reviewer",
        text: "---\nname: reviewer\ndescription: Checking changes before claude finishes\nmodel: opus\n"
            + "tools: Read, Grep, Glob\n---\n\n"
            + "Read the diff with fresh eyes. List real problems by file and line, most severe first.\n"
    )
    private static let testsLine = hook(
        "tests",
        "Run swift test",
        about: "Keeps claude working until the tests pass",
        at: "Stop",
        command: #"sh "${CLAUDE_PLUGIN_ROOT}/hooks/tests/check.sh""#,
        files: [file("check.sh", "#!/bin/sh\nswift test >&2 || exit 2\n")]
    )

    private static func file(_ path: String, _ text: String) -> FlowLineFile {
        FlowLineFile(path: path, data: Data(text.utf8))
    }

    private static func skill(
        _ name: String,
        _ title: String,
        group: String? = nil,
        when: String,
        _ text: String,
        files: [FlowLineFile] = []
    ) -> FlowLine {
        FlowLine(
            FlowPlace(kind: .skill, name: name),
            title: title,
            group: group,
            text: "---\nname: \(name)\ndescription: \(when)\n---\n\n\(text)\n",
            files: files
        )
    }

    static func hook(
        _ name: String,
        _ title: String,
        enabled: Bool = true,
        group: String? = nil,
        about: String = "",
        at event: String,
        matcher: String? = nil,
        command: String,
        files: [FlowLineFile] = [],
        lost: FlowLoss? = nil
    ) -> FlowLine {
        let matched = matcher.map { "\n        \"matcher\": \(JSONText.quoted($0))," } ?? ""
        let text = """
            {
              "hooks": {
                "\(event)": [
                  {\(matched)
                    "hooks": [
                      { "type": "command", "command": \(JSONText.quoted(command)), "timeout": 600 }
                    ]
                  }
                ]
              }
            }

            """
        return FlowLine(
            FlowPlace(agent: .claude, kind: .hook, name: name),
            title: title,
            enabled: enabled,
            group: group,
            about: about,
            text: text,
            files: files,
            lost: lost
        )
    }
}
#endif

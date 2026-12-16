#if DEBUG
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation

/// Sample flows for Settings › Flows, written as files.
///
/// Mine (the default, its swift test waiting for Allow), Strict review with every kind of line, a
/// Swift set of two lines, a plan check before approving a plan, its swift test waiting for Allow
/// too and an imported plugin, and Fast. Some lines have an About, some do not.
enum FlowsHarnessFixture {
    /// The imported plugin's copy.
    enum PluginCopy {
        /// Read and allowed.
        case allowed
        /// Its `plugin.json` is not JSON.
        case broken
        /// Updated from git: the copy allowed before still loads, the newer one adds a hook and waits
        /// for Allow.
        case updated
    }

    /// The flows by folder: the name, then each line's file name and text, in order.
    private struct Fixture {
        var slug: String
        var name: String
        var lines: [(String, String)]
        var sets: [FlowSet]

        init(_ slug: String, _ name: String, _ lines: [(String, String)], sets: [FlowSet] = []) {
            self.slug = slug
            self.name = name
            self.lines = lines
            self.sets = sets
        }
    }

    private static let flows: [Fixture] = [
        Fixture(
            "mine",
            "Mine",
            [
                ("ctx", rule("Keep the main context clean", ctxText)),
                ("plan", rule("Plan before big changes", planText)),
                ("worker", worker), ("worker-done", workerDone), ("reviewer", reviewer), ("review", review),
                ("tests", tests),
            ]
        ),
        Fixture(
            "strict-review",
            "Strict review",
            [
                ("ctx", rule("Keep the main context clean", ctxText)),
                ("plan", rule("Plan before big changes", planText)),
                (
                    "status",
                    line(
                        "message-command",
                        "Add git status to each message",
                        ["about: Tells claude which files are changed", "time-limit: 60"],
                        "git status --short"
                    )
                ),
                (
                    "swift",
                    line(
                        "rule-when-fits",
                        "Swift style",
                        ["set: swift", "when: Writing or reviewing Swift code"],
                        "Structured concurrency only, no DispatchQueue. Comments say why, not what."
                    )
                ),
                (
                    "release-notes",
                    line("skill", "release-notes", ["when: Writing release notes from the git log"], "Group by type.")
                ),
                ("worker", worker), ("worker-done", workerDone), ("reviewer", reviewer),
                (
                    "explorer",
                    line(
                        "role",
                        "Explorer",
                        [
                            "call-it-for: Finding where something lives in the code", "model: haiku",
                            "access: read-only",
                        ],
                        "Find the files and symbols asked for. Paths and one line each."
                    )
                ),
                ("review", review), ("tests", tests),
                (
                    "format",
                    line(
                        "tool-check",
                        "After each edit: swift format",
                        [
                            "set: swift", "about: Formats the edited file", "timing: after", "tools: Edit, Write",
                            "action: command", "time-limit: 60",
                        ],
                        #"swift format -i "$FILE""#
                    )
                ),
                (
                    "plan-gate",
                    line(
                        "tool-check",
                        "Plan check before approval",
                        [
                            "about: Stops a long plan without its tasks and critic", "timing: before",
                            "tools: ExitPlanMode", "action: command", "time-limit: 10", "block: once",
                        ],
                        #"jq -r '.tool_input.plan' | grep -q '## Critic' || { echo 'The plan has no critic.'; exit 2; }"#
                    )
                ),
                (
                    "commit",
                    line(
                        "tool-check",
                        "Before git commit: remind the commit style",
                        ["timing: before", "tools: Bash: git commit", "action: reminder"],
                        "Conventional commits: type(scope): subject, in English, no trailing period."
                    )
                ),
                (
                    "precompact",
                    line(
                        "raw-hook",
                        "PreCompact · ./scripts/save-notes.sh",
                        ["event: PreCompact", "matcher: auto"],
                        #"{ "type": "command", "command": "./scripts/save-notes.sh", "timeout": 60 }"#
                    )
                ),
                ("team", line("plugin", "team-conventions", ["plugin: team-conventions"], "")),
            ],
            sets: [
                FlowSet(id: "swift", name: "Swift", about: "How Swift is written here, and formatted after each edit")
            ]
        ),
        Fixture("fast", "Fast", [("plan", rule("Plan before big changes", planText))]),
    ]

    /// Lines the user allowed; the swift tests of Mine and Strict review are left waiting.
    private static let allowed = [
        ("mine", "worker-done"), ("strict-review", "status"), ("strict-review", "worker-done"),
        ("strict-review", "format"), ("strict-review", "plan-gate"),
        ("strict-review", "precompact"), ("strict-review", "release-notes"),
    ]

    /// The files next to `SKILL.md` of each skill folder, by line id: path and text.
    private static let skillFiles: [String: [(String, String)]] = [
        "release-notes": [
            ("scripts/collect.sh", "#!/bin/sh\ngit log --oneline \"$1..HEAD\"\n"),
            ("template.md", "## Features\n\n## Fixes\n"),
        ]
    ]

    /// Writes the flows into `folder`, the support folder's `flows/`, skills as folders, and the
    /// imported plugin's copy as `plugin` says.
    static func write(into folder: URL, plugin: PluginCopy = .allowed) {
        let manager = FileManager.default
        for flow in flows {
            let directory = folder.appending(path: flow.slug, directoryHint: .isDirectory)
            try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let manifest = FlowManifest(name: flow.name, lines: flow.lines.map(\.0), sets: flow.sets)
            manager.createFile(
                atPath: directory.appending(path: FlowFile.manifestName).path(percentEncoded: false),
                contents: FlowFile.serialize(manifest)
            )
            // A line of a set is in the set's folder, as Drakkar writes it; a "when the role
            // finishes" line in its role's.
            let parsed = Flow(
                slug: flow.slug,
                manifest: manifest,
                lines: flow.lines.compactMap {
                    try? FlowFile.parseLine($0.1, id: $0.0, reserved: AgentDefinitions.known.reservedFlowNames)
                }
            )
            for (id, text) in flow.lines {
                let set = parsed.line(id).flatMap(parsed.setOf)
                let parent = set.map { directory.appending(path: $0, directoryHint: .isDirectory) } ?? directory
                try? manager.createDirectory(at: parent, withIntermediateDirectories: true)
                var file = parent.appending(path: FlowFile.fileName(of: id))
                if text.contains("\nkind: skill\n") {
                    let skill = parent.appending(path: id, directoryHint: .isDirectory)
                    for (path, contents) in skillFiles[id] ?? [] {
                        let executable = path.hasSuffix(".sh")
                        let url = skill.appending(path: path)
                        try? manager.createDirectory(
                            at: url.deletingLastPathComponent(),
                            withIntermediateDirectories: true
                        )
                        manager.createFile(
                            atPath: url.path(percentEncoded: false),
                            contents: Data(contents.utf8),
                            attributes: [.posixPermissions: executable ? 0o755 : 0o644]
                        )
                    }
                    try? manager.createDirectory(at: skill, withIntermediateDirectories: true)
                    file = skill.appending(path: FlowFile.skillFileName)
                }
                manager.createFile(atPath: file.path(percentEncoded: false), contents: Data(text.utf8))
            }
        }
        writePlugin(
            into: ClaudeFlowPlugins.root(in: AppSupportFolder(url: folder.deletingLastPathComponent())),
            copy: plugin
        )
    }

    /// An imported plugin, team-conventions from git: 4 skills, 1 agent, hooks; an update keeps the
    /// copy before them without the hooks.
    private static func writePlugin(into plugins: URL, copy: PluginCopy) {
        let imported = plugins.appending(path: "imported", directoryHint: .isDirectory)
        let source = #""git": "https://github.com/acme/claude-conventions.git""#
        let record =
            copy == .updated
            ? #"{"source": {\#(source)}, "current": "team-conventions@1.1.0", "loaded": "team-conventions@1.0.0"}"#
            : #"{"source": {\#(source)}, "current": "team-conventions@1.0.0"}"#
        write(["imported.json": #"{"version": 2, "plugins": {"team-conventions": \#(record)}}"#], into: plugins)
        guard copy == .updated else {
            write(
                pluginFiles(broken: copy == .broken, hooks: true),
                into: imported.appending(path: "team-conventions@1.0.0")
            )
            return
        }
        write(pluginFiles(broken: false, hooks: false), into: imported.appending(path: "team-conventions@1.0.0"))
        write(
            pluginFiles(broken: false, hooks: true, version: "1.1.0"),
            into: imported.appending(path: "team-conventions@1.1.0")
        )
    }

    private static func pluginFiles(broken: Bool, hooks: Bool, version: String = "1.0.0") -> [String: String] {
        var files = [
            ".claude-plugin/plugin.json": broken
                ? "{\n  \"name\": \"team-conventions\",,\n  \"version\": \"\(version)\"\n}"
                : #"{"name": "team-conventions", "version": "\#(version)"}"#,
            "skills/commits/SKILL.md": "---\nname: commits\ndescription: Writing commits\n---\nConventional commits.",
            "skills/reviews/SKILL.md": "---\nname: reviews\ndescription: Reviewing\n---\nBe kind.",
            "skills/naming/SKILL.md": "---\nname: naming\ndescription: Naming\n---\nSay what it is.",
            "skills/docs/SKILL.md": "---\nname: docs\ndescription: Writing docs\n---\nShort.",
            "agents/linter.md": "---\nname: linter\ndescription: Linting\n---\nLint.",
        ]
        if hooks {
            files["hooks/hooks.json"] =
                #"{"hooks": {"PostToolUse": [{"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "./lint.sh"}]}]}}"#
        }
        return files
    }

    private static func write(_ files: [String: String], into root: URL) {
        for (path, text) in files {
            let file = root.appending(path: path, directoryHint: .notDirectory)
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data(text.utf8))
        }
    }

    /// Allows the lines listed in `allowed` and, unless it is `.updated`, the plugin; puts drakkar on
    /// Strict review.
    @MainActor
    static func settle(_ store: AppStore, projects: URL, plugin: PluginCopy = .allowed) async {
        for (flow, line) in allowed {
            guard let shown = store.flows.flow(flow)?.line(line) else { continue }
            try? await store.flows.approveLine(line, in: flow, as: shown)
        }
        if plugin != .updated {
            for imported in store.flows.importedPlugins {
                try? await store.flows.allowPlugin(imported)
            }
        }
        // claude added the swift tests through the flow tools: the page names it.
        for flow in ["mine", "strict-review"] {
            guard let waiting = store.flows.flow(flow)?.lines.first(where: { $0.title == "Run swift test" }) else {
                continue
            }
            try? await store.flows.saveLine(waiting, in: flow, approvedByUser: false, changedBy: .agent(.claude))
        }
        store.flows.setFlow(
            "strict-review",
            forProject: projects.appending(path: "drakkar", directoryHint: .isDirectory)
        )
    }

    private static let ctxText =
        "Hand searching, reading and edits to the Worker and keep only its short report here. One-line fixes you may do yourself."
    private static let planText =
        "If a change touches more than three files, write a short plan first and wait for my OK."
    private static let worker = line(
        "role",
        "Worker",
        ["call-it-for: A task that needs searching, reading many files, edits or tests", "access: can-edit"],
        "Do the task you are given. Reply with a short report: what changed, where, what is left."
    )
    private static let workerDone = line(
        "role-done",
        "When it finishes: swift build",
        ["role: worker", "time-limit: 300"],
        "swift build"
    )
    private static let reviewer = line(
        "role",
        "Reviewer",
        ["call-it-for: Checking changes before claude finishes", "model: opus", "access: read-only"],
        "Read the diff with fresh eyes. List real problems by file and line, most severe first. Change nothing."
    )
    private static let review = line(
        "finish-check",
        "The Reviewer checks the changes",
        ["condition: files-changed", "action: hand-to", "role: reviewer"],
        "Review the changes of this reply."
    )
    private static let tests = line(
        "finish-check",
        "Run swift test",
        [
            "about: Keeps claude working until the tests pass", "condition: files-changed", "action: command",
            "time-limit: 600",
        ],
        "swift test"
    )

    private static func rule(_ title: String, _ text: String) -> String {
        line("rule", title, [], text)
    }

    private static func line(_ kind: String, _ title: String, _ fields: [String], _ text: String) -> String {
        (["---", "kind: \(kind)", "title: \(title)"] + fields + ["---", "", text, ""]).joined(separator: "\n")
    }
}
#endif

import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Flow plugin builder")
struct FlowPluginBuilderTests {
    static let flow = Flow(
        slug: "work",
        name: "Work",
        lines: [
            FlowLine(id: "tests-first", title: "Tests first", kind: .rule(text: "Write the test first.")),
            FlowLine(
                id: "migrations",
                title: "Migrations",
                kind: .ruleWhenFits(when: "Changing the database: schema or data", text: "Add a migration.")
            ),
            FlowLine(
                id: "release",
                title: "Release",
                kind: .skill(FlowSkill(name: "ship-it", when: "The user asks to release", body: "Tag and push."))
            ),
            FlowLine(
                id: "reviewer",
                title: "Reviewer",
                kind: .role(
                    FlowRole(callItFor: "Reviewing the diff", instructions: "List real problems only.", model: .sonnet)
                )
            ),
            FlowLine(
                id: "fixer",
                title: "Fixer",
                kind: .role(
                    FlowRole(callItFor: "Fixing what the reviewer found", instructions: "Fix it.", access: .canEdit)
                )
            ),
            FlowLine(
                id: "old-role",
                title: "Old role",
                enabled: false,
                kind: .role(FlowRole(callItFor: "Nothing", instructions: "Off."))
            ),
            FlowLine(
                id: "old-skill",
                title: "Old skill",
                enabled: false,
                kind: .skill(FlowSkill(name: "old-skill", when: "never", body: "Off."))
            ),
            FlowLine(id: "run-tests", title: "Tests", kind: .messageCommand(FlowCommand(command: "swift test"))),
        ]
    )

    /// A builder whose plugins' root is a new folder, which the caller removes.
    private static func builder() throws -> (FlowPluginBuilder, URL) {
        let root = try LocalDisk().makeFolder(named: "flow-plugins")
        return (FlowPluginBuilder(setup: FlowPluginSetup(root: root), platform: InProcessHost.systemPlatform), root)
    }

    @Test("plugin.json names the plugin drakkar whatever the flow is called")
    func manifest() throws {
        let files = ClaudeFlowPlugin.files(of: Self.flow, hooks: nil)
        let data = Data(try #require(files[".claude-plugin/plugin.json"]).utf8)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["name"] as? String == "drakkar")
        #expect(json["version"] as? String == "1.0.0")
        #expect((json["description"] as? String)?.contains("“Work”") == true)
        #expect((json["author"] as? [String: String]) == ["name": "Drakkar"])
    }

    @Test("Roles become agents: model, and only the reading tools for read only")
    func agents() throws {
        let files = ClaudeFlowPlugin.files(of: Self.flow, hooks: nil)
        #expect(
            files["agents/reviewer.md"] == """
                ---
                name: reviewer
                description: "Reviewing the diff"
                model: sonnet
                tools: Read, Grep, Glob, WebFetch, WebSearch
                ---

                List real problems only.

                """
        )
        #expect(
            files["agents/fixer.md"] == """
                ---
                name: fixer
                description: "Fixing what the reviewer found"
                model: inherit
                ---

                Fix it.

                """
        )
        for (model, value) in [(FlowRole.Model.opus, "opus"), (.haiku, "haiku"), (.sameAsMain, "inherit")] {
            let file = ClaudeFlowPlugin.agentFile(
                name: "x",
                role: FlowRole(callItFor: "y", instructions: "", model: model)
            )
            #expect(file.contains("\nmodel: \(value)\n"))
            #expect(file.hasSuffix("---\n"))
        }
    }

    @Test("Skills and when-it-fits rules become skills; disabled lines, Always rules and commands do not")
    func skills() {
        let files = ClaudeFlowPlugin.files(of: Self.flow, hooks: nil)
        #expect(
            files["skills/ship-it/SKILL.md"] == """
                ---
                name: ship-it
                description: "The user asks to release"
                ---

                Tag and push.

                """
        )
        #expect(
            files["skills/migrations/SKILL.md"] == """
                ---
                name: migrations
                description: "Changing the database: schema or data"
                ---

                Add a migration.

                """
        )
        #expect(
            Set(files.keys) == [
                ".claude-plugin/plugin.json", "skills/ship-it/SKILL.md", "skills/migrations/SKILL.md",
                "agents/reviewer.md", "agents/fixer.md",
            ]
        )
    }

    @Test("A skill folder is copied whole: its files as they are, executable ones still executable")
    func skillFolder() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let files = [
            FlowSkillFile(path: "scripts/collect.sh", data: Data("#!/bin/sh\n".utf8), digest: "", executable: true),
            FlowSkillFile(path: "template.md", data: Data("## Notes\n".utf8), digest: ""),
        ]
        let skill = FlowSkill(name: "notes", when: "Notes", body: "Fill template.md.", files: files)
        var flow = Flow(slug: "work", name: "Work", lines: [FlowLine(id: "notes", title: "Notes", kind: .skill(skill))])
        let folder = try await writer.build(flow).appending(path: "skills/notes")
        #expect(
            try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8).contains("Fill template.md.")
        )
        #expect(try String(contentsOf: folder.appending(path: "template.md"), encoding: .utf8) == "## Notes\n")
        let script = folder.appending(path: "scripts/collect.sh").path(percentEncoded: false)
        #expect(try FileManager.default.attributesOfItem(atPath: script)[.posixPermissions] as? Int == 0o755)

        // A file that loses its execute permission rebuilds the plugin.
        var plain = skill
        plain.files[0].executable = false
        flow.lines[0].kind = .skill(plain)
        _ = try await writer.build(flow)
        #expect(try FileManager.default.attributesOfItem(atPath: script)[.posixPermissions] as? Int != 0o755)
    }

    @Test("Descriptions are one quoted YAML line; a second skill with a taken name is left out")
    func quoting() {
        #expect(ClaudeFlowPlugin.yamlString("a \"b\": c\nd/e") == #""a \"b\": c d/e""#)
        let flow = Flow(
            slug: "f",
            name: "F",
            lines: [
                FlowLine(id: "deploy", title: "Deploy", kind: .ruleWhenFits(when: "first", text: "One.")),
                FlowLine(
                    id: "other",
                    title: "Other",
                    kind: .skill(FlowSkill(name: "deploy", when: "second", body: "Two."))
                ),
            ]
        )
        #expect(ClaudeFlowPlugin.files(of: flow, hooks: nil)["skills/deploy/SKILL.md"]?.contains("One.") == true)
        #expect(ClaudeFlowPlugin.files(of: flow, hooks: #"{"hooks": {}}"#)["hooks/hooks.json"] == #"{"hooks": {}}"#)
    }

    @Test("A build replaces the folder whole; a flow that is gone loses its plugin")
    func build() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let folder = try await writer.build(Self.flow)
        let reviewer = folder.appending(path: "agents/reviewer.md")
        #expect(FileManager.default.fileExists(atPath: reviewer.path(percentEncoded: false)))

        var changed = Self.flow
        changed.lines.removeAll { $0.id == "reviewer" }
        try await writer.build(changed)
        #expect(!FileManager.default.fileExists(atPath: reviewer.path(percentEncoded: false)))
        #expect(
            FileManager.default.fileExists(
                atPath: folder.appending(path: "agents/fixer.md").path(percentEncoded: false)
            )
        )
        let built = folder.deletingLastPathComponent().path(percentEncoded: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: built) == ["work"])

        await writer.sync(flows: [Flow(slug: "default", name: "Default")], projects: [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: built) == ["default"])
    }

    @Test("A flow whose name is no slug is neither built nor linked: its folder would lie outside the built ones")
    func badNameSkipped() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/app")
        let built = writer.builtFolder(of: "work").deletingLastPathComponent()
        let escaping = Flow(slug: "../escape", name: "Escape")
        let linked = await writer.sync(
            flows: [Self.flow, escaping],
            projects: [FlowPluginProject(root: root, flow: "../escape")]
        )
        #expect(linked.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: built.appending(path: "../escape").path(percentEncoded: false)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: built.path(percentEncoded: false)) == ["work"])
        await #expect(throws: FlowPluginFailure.self) { try await writer.link(root, to: "..") }
    }

    @Test("A project's folder keeps its path; its drakkar link swaps to the new flow")
    func link() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/My App/", directoryHint: .isDirectory)
        let other = Flow(slug: "other", name: "Other")
        let linked = await writer.sync(
            flows: [Self.flow, other],
            projects: [
                FlowPluginProject(root: root, flow: "work"),
                FlowPluginProject(root: URL(filePath: "/Users/dev/Other"), flow: "missing"),
            ]
        )
        #expect(linked == [root])
        let folder = writer.projectFolder(forProject: root)
        #expect(folder.lastPathComponent.hasPrefix("my-app-"))
        #expect(folder == writer.projectFolder(forProject: URL(filePath: "/Users/dev/Projects/My App")))
        #expect(folder != writer.projectFolder(forProject: URL(filePath: "/Users/dev/Old/My App")))
        let link = folder.appending(path: "drakkar").path(percentEncoded: false)
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: link)
                == writer.builtFolder(of: "work").path(percentEncoded: false)
        )
        #expect(FileManager.default.fileExists(atPath: link + "/agents/reviewer.md"))

        try await writer.link(root, to: "other")
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: link)
                == writer.builtFolder(of: "other").path(percentEncoded: false)
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["drakkar"])
    }

    @Test("A project with no flow to point at loses its link and folder instead of keeping a dangling one")
    func unlink() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/app")
        let folder = writer.projectFolder(forProject: root).path(percentEncoded: false)
        #expect(
            await writer.sync(flows: [Self.flow], projects: [FlowPluginProject(root: root, flow: "work")]) == [root]
        )
        #expect(FileManager.default.fileExists(atPath: folder + "/drakkar/agents/reviewer.md"))

        // The flow is gone: its built folder goes, and so does the link to it.
        #expect(await writer.sync(flows: [], projects: [FlowPluginProject(root: root, flow: "work")]).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/drakkar")) == nil)

        await writer.sync(flows: [Self.flow], projects: [FlowPluginProject(root: root, flow: "work")])
        #expect(await writer.sync(flows: [Self.flow], projects: [FlowPluginProject(root: root, flow: nil)]).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder))
    }

    @Test(
        "Imported plugins link next to drakkar; a clash with drakkar, a repeated name or another machine's is not linked"
    )
    func linking() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/App", directoryHint: .isDirectory)
        let flow = Flow(slug: "work", name: "Work")
        let one = temp.appending(path: "imported/one", directoryHint: .isDirectory)
        let other = temp.appending(path: "imported/other", directoryHint: .isDirectory)
        let elsewhere = try LocalDisk().makeFolder(named: "elsewhere")
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        for folder in [one, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let plugins = [
            FlowPluginLink(name: "one", folder: one),
            FlowPluginLink(name: "drakkar", folder: other),
            FlowPluginLink(name: "one", folder: other),
            // A plugin imported on another machine: its folder is not this machine's.
            FlowPluginLink(name: "far", folder: elsewhere),
        ]
        await writer.sync(flows: [flow], projects: [FlowPluginProject(root: root, flow: "work", plugins: plugins)])
        let folder = writer.projectFolder(forProject: root)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["drakkar", "one"])
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: folder.appending(path: "one").path)
                == one.path(percentEncoded: false)
        )
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: folder.appending(path: "drakkar").path)
                == writer.builtFolder(of: "work").path(percentEncoded: false)
        )

        await writer.sync(flows: [flow], projects: [FlowPluginProject(root: root, flow: "work")])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["drakkar"])
        await writer.sync(flows: [flow], projects: [FlowPluginProject(root: root, flow: nil, plugins: plugins)])
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("A project's folder is named by its folder name and a hash of its path")
    func projectKey() {
        let root = URL(filePath: "/Users/dev/Projects/My App/", directoryHint: .isDirectory)
        // The first 6 bytes of the SHA-256 of the path without its trailing slash.
        let digest = SHA256Digest.hex(of: Data("/Users/dev/Projects/My App".utf8)).prefix(12)
        #expect(ClaudeFlowPlugin.projectKey(for: root) == "my-app-\(digest)")
        #expect(ClaudeFlowPlugin.plainName(of: "Claude-Tools_2") == "tools-2")
        #expect(ClaudeFlowPlugin.plainName(of: "Проект") == "project")
        #expect(ClaudeFlowPlugin.plainName(of: String(repeating: "a", count: 60)).count == 48)
        let named = ClaudeFlowPlugin.projectKey(for: URL(filePath: "/p/Проект")) { _ in "proekt" }
        #expect(named.hasPrefix("proekt-"))
    }

    @Test(
        "A plugin rebuilt over the one there takes its place whole, swapped or, where the machine cannot, stepped aside",
        arguments: [false, true]
    )
    func rebuildSwaps(canSwap: Bool) async throws {
        let temp = try LocalDisk().makeFolder(named: "flow-plugins")
        defer { try? FileManager.default.removeItem(at: temp) }
        // A platform of the tests cannot swap on macOS; the system's can.
        let platform = canSwap ? InProcessHost.systemPlatform : RecordingPlatform()
        let writer = FlowPluginBuilder(setup: FlowPluginSetup(root: temp), platform: platform)
        var flow = Self.flow
        try await writer.build(flow)
        flow.lines.removeAll { $0.id == "fixer" }
        let folder = try await writer.build(flow)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "agents/fixer.md").path))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "agents/reviewer.md").path))
        // Neither the staging folder nor the old plugin is left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.appending(path: "built").path) == ["work"])
    }

    @Test("A project whose flow's plugin is gone loses its folder, though the builder was not told of the project")
    func unlinksGone() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/app", directoryHint: .isDirectory)
        let folder = writer.projectFolder(forProject: root).path(percentEncoded: false)
        await writer.sync(flows: [Self.flow], projects: [FlowPluginProject(root: root, flow: "work")])
        #expect(FileManager.default.fileExists(atPath: folder + "/drakkar/agents/reviewer.md"))

        // As a host started again knows no project: the flow is gone, and so is the folder that pointed at it.
        await writer.sync(flows: [Flow(slug: "other", name: "Other")], projects: [])
        #expect(!FileManager.default.fileExists(atPath: folder))
    }
}

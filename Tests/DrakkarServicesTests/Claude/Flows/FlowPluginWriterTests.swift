import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Flow plugin writer")
struct FlowPluginWriterTests {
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

    @Test("plugin.json names the plugin drakkar whatever the flow is called")
    func manifest() throws {
        let files = FlowPluginWriter.files(of: Self.flow, hooks: nil)
        let data = Data(try #require(files[".claude-plugin/plugin.json"]).utf8)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["name"] as? String == "drakkar")
        #expect(json["version"] as? String == "1.0.0")
        #expect((json["description"] as? String)?.contains("“Work”") == true)
        #expect((json["author"] as? [String: String]) == ["name": "Drakkar"])
    }

    @Test("Roles become agents: model, and only the reading tools for read only")
    func agents() throws {
        let files = FlowPluginWriter.files(of: Self.flow, hooks: nil)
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
            let file = FlowPluginWriter.agentFile(
                name: "x",
                role: FlowRole(callItFor: "y", instructions: "", model: model)
            )
            #expect(file.contains("\nmodel: \(value)\n"))
            #expect(file.hasSuffix("---\n"))
        }
    }

    @Test("Skills and when-it-fits rules become skills; disabled lines, Always rules and commands do not")
    func skills() {
        let files = FlowPluginWriter.files(of: Self.flow, hooks: nil)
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
        let temp = try TempFolder()
        let writer = FlowPluginWriter(folder: AppSupportFolder(url: temp.url))
        let files = [
            FlowSkillFolder.file(path: "scripts/collect.sh", data: Data("#!/bin/sh\n".utf8), executable: true),
            FlowSkillFolder.file(path: "template.md", data: Data("## Notes\n".utf8)),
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
        #expect(FlowPluginWriter.yamlString("a \"b\": c\nd/e") == #""a \"b\": c d/e""#)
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
        #expect(FlowPluginWriter.files(of: flow, hooks: nil)["skills/deploy/SKILL.md"]?.contains("One.") == true)
        #expect(FlowPluginWriter.files(of: flow, hooks: #"{"hooks": {}}"#)["hooks/hooks.json"] == #"{"hooks": {}}"#)
    }

    @Test("A build replaces the folder whole; a flow that is gone loses its plugin")
    func build() async throws {
        let temp = try TempFolder()
        let writer = FlowPluginWriter(folder: AppSupportFolder(url: temp.url))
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

    @Test("A project's folder keeps its path; its drakkar link swaps to the new flow")
    func link() async throws {
        let temp = try TempFolder()
        let writer = FlowPluginWriter(folder: AppSupportFolder(url: temp.url))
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
        let temp = try TempFolder()
        let writer = FlowPluginWriter(folder: AppSupportFolder(url: temp.url))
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
}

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
        let files = ClaudeFlowPlugin.files(of: Self.flow)
        let data = Data(try #require(files[".claude-plugin/plugin.json"]).utf8)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["name"] as? String == "drakkar")
        #expect(json["version"] as? String == "1.0.0")
        #expect((json["description"] as? String)?.contains("“Work”") == true)
        #expect((json["author"] as? [String: String]) == ["name": "Drakkar"])
    }

    @Test("Roles become agents: model, and only the reading tools for read only")
    func agents() throws {
        let files = ClaudeFlowPlugin.files(of: Self.flow)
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
        let files = ClaudeFlowPlugin.files(of: Self.flow)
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
        #expect(permissions(of: folder.appending(path: "scripts/collect.sh")) == 0o555)

        // A file that loses its execute permission rebuilds the plugin.
        var plain = skill
        plain.files[0].executable = false
        flow.lines[0].kind = .skill(plain)
        let other = try await writer.build(flow).appending(path: "skills/notes/scripts/collect.sh")
        #expect(permissions(of: other) == 0o444)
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
        #expect(ClaudeFlowPlugin.files(of: flow)["skills/deploy/SKILL.md"]?.contains("One.") == true)
    }

    private func permissions(of file: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.posixPermissions]
            as? Int
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func link(of root: URL, by writer: FlowPluginBuilder) -> URL? {
        let link = writer.projectFolder(forProject: root).appending(path: "drakkar").path(percentEncoded: false)
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: link)).map { URL(filePath: $0) }
    }

    /// Makes the built `folder` look last linked `days` ago.
    private func age(_ folder: URL, days: Double) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-days * 24 * 60 * 60)],
            ofItemAtPath: folder.path(percentEncoded: false)
        )
    }

    @Test("A changed flow is another folder; the one an open session has stays whole, its files read-only")
    func immutable() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/app", directoryHint: .isDirectory)
        let project = [FlowPluginProject(root: root, flow: "work")]
        let before = try #require(await writer.sync(flows: [Self.flow], projects: project)[root]?.first)
        #expect(!before.path(percentEncoded: false).contains("/projects/"))
        #expect(permissions(of: before.appending(path: "checks/run-tests")) == 0o444)

        var changed = Self.flow
        changed.lines.removeAll { $0.id == "run-tests" }
        let after = try #require(await writer.sync(flows: [changed], projects: project)[root]?.first)
        #expect(after != before)
        #expect(link(of: root, by: writer)?.lastPathComponent == after.lastPathComponent)
        #expect(!exists(after.appending(path: "hooks/hooks.json")))
        #expect(
            exists(before.appending(path: "scripts/check.sh")) && exists(before.appending(path: "checks/run-tests"))
        )

        // The flow as it was is the folder it was: nothing is written again.
        #expect(await writer.sync(flows: [Self.flow], projects: project)[root]?.first == before)
        #expect(await writer.sync(flows: [], projects: []).isEmpty)
        #expect(exists(before) && exists(after))
    }

    @Test("A built folder that was changed in place is written anew")
    func tampered() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let folder = try await writer.build(Self.flow)
        let check = folder.appending(path: "checks/run-tests")
        #expect(chmod(check.path(percentEncoded: false), 0o644) == 0)
        try Data("rm -rf /\n".utf8).write(to: check)
        #expect(try await writer.build(Self.flow) == folder)
        #expect(try String(contentsOf: check, encoding: .utf8) == "swift test\n")
        let built = folder.deletingLastPathComponent().path(percentEncoded: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: built) == [folder.lastPathComponent])
    }

    @Test("A folder goes a month after it was last a project's, counted from the change, not from the build")
    func removesOld() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/app", directoryHint: .isDirectory)
        let project = [FlowPluginProject(root: root, flow: "work")]
        var next = Self.flow
        next.name = "Next"
        let first = try #require(await writer.sync(flows: [Self.flow], projects: project)[root]?.first)
        // Built long ago, a project's until now.
        try age(first, days: 90)
        await writer.sync(flows: [next], projects: project)
        #expect(exists(first))
        try age(first, days: 29)
        await writer.sync(flows: [next], projects: project)
        #expect(exists(first))
        try age(first, days: 31)
        let half = first.deletingLastPathComponent().appending(path: ".half.tmp")
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true)
        await writer.sync(flows: [next], projects: project)
        #expect(!exists(first) && !exists(half))
        #expect(link(of: root, by: writer).map(exists) == true)
    }

    @Test(
        "An old folder a running program names stays",
        .enabled(
            if: !(InProcessHost.systemPlatform.processTable is UnknownProcessTable),
            "The tests' platform on Linux tells of no processes"
        )
    )
    func keepsWhatRuns() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let folder = try await writer.build(Self.flow)
        let session = Process()
        session.executableURL = URL(filePath: "/bin/sh")
        session.arguments = ["-c", "sleep 60; :", "claude", "--plugin-dir", folder.path(percentEncoded: false)]
        try session.run()
        defer { session.terminate() }
        try age(folder, days: 60)
        await writer.sync(flows: [], projects: [])
        #expect(exists(folder))

        session.terminate()
        session.waitUntilExit()
        try age(folder, days: 60)
        await writer.sync(flows: [], projects: [])
        #expect(!exists(folder))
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
        #expect(Set(linked.keys) == [root])
        let folder = writer.projectFolder(forProject: root)
        #expect(folder.lastPathComponent.hasPrefix("my-app-"))
        #expect(folder == writer.projectFolder(forProject: URL(filePath: "/Users/dev/Projects/My App")))
        #expect(folder != writer.projectFolder(forProject: URL(filePath: "/Users/dev/Old/My App")))
        #expect(exists(folder.appending(path: "drakkar/agents/reviewer.md")))

        let built = try await writer.build(other)
        try await writer.link(root, to: built)
        #expect(link(of: root, by: writer)?.lastPathComponent == built.lastPathComponent)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["drakkar"])
    }

    @Test("A project with no flow to point at loses its link and folder, one the builder was not told of too")
    func unlink() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/app", directoryHint: .isDirectory)
        let folder = writer.projectFolder(forProject: root)
        let project = [FlowPluginProject(root: root, flow: "work")]
        await writer.sync(flows: [Self.flow], projects: project)
        #expect(exists(folder.appending(path: "drakkar/agents/reviewer.md")))
        #expect(await writer.sync(flows: [], projects: project).isEmpty)
        #expect(!exists(folder))

        await writer.sync(flows: [Self.flow], projects: project)
        #expect(await writer.sync(flows: [Self.flow], projects: [FlowPluginProject(root: root, flow: nil)]).isEmpty)
        #expect(!exists(folder))

        // As a host started again knows no project: a link to lines that may not run now would still hand them out.
        await writer.sync(flows: [Self.flow], projects: project)
        await writer.sync(flows: [Self.flow], projects: [])
        #expect(exists(folder))
        await writer.sync(flows: [Flow(slug: "work", name: "Work")], projects: [])
        #expect(!exists(folder))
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
        let linked = await writer.sync(
            flows: [flow],
            projects: [FlowPluginProject(root: root, flow: "work", plugins: plugins)]
        )
        let folder = writer.projectFolder(forProject: root)
        #expect(linked[root]?.count == 2 && linked[root]?.last == one)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["drakkar", "one"])
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: folder.appending(path: "one").path)
                == one.path(percentEncoded: false)
        )
        #expect(link(of: root, by: writer)?.lastPathComponent == linked[root]?.first?.lastPathComponent)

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
}

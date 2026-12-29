import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Flow plugin builder")
struct FlowPluginBuilderTests {
    private static let reviewer = "---\nname: reviewer\ndescription: Reviewing\nmade-up: 1\n---\n\nList problems.\n"

    static let flow = Flow(
        slug: "work",
        name: "Work",
        lines: [
            FlowLine(FlowPlace(kind: .rule, name: "tests-first"), text: "Write the test first."),
            FlowLine(FlowPlace(kind: .skill, name: "ship-it"), text: "---\nname: ship-it\n---\nTag and push."),
            FlowLine(FlowPlace(agent: .claude, kind: .subagent, name: "reviewer"), text: reviewer),
            FlowLine(FlowPlace(agent: .claude, kind: .subagent, name: "old"), enabled: false, text: "Off."),
            FlowHooksTests.hook(
                "run-tests",
                #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "sh check.sh"}]}]}}"#,
                files: [FlowLineFile(path: "check.sh", data: Data("swift test\n".utf8))]
            ),
        ]
    )

    /// A builder whose plugins' root is a new folder, which the caller removes.
    private static func builder() throws -> (FlowPluginBuilder, URL) {
        let data = try LocalDisk().makeFolder(named: "flow-plugins-data")
        return (
            builder(of: .claude, dialect: ClaudeFlowDialect(), in: data), FlowPluginLayout.root(of: .claude, in: data)
        )
    }

    private static func builder(of agent: AgentKind, dialect: any FlowDialect, in data: URL) -> FlowPluginBuilder {
        FlowPluginBuilder(
            agent: agent,
            dialect: dialect,
            setup: FlowPluginSetup(folder: data),
            platform: InProcessHost.systemPlatform
        )
    }

    #if DEBUG
        private struct OneFileDialect: FlowDialect {
            let rulesLimit: Int? = 100
            let reservedNames: [String] = []
            func hookFolder(_ name: String) -> String { name }
            func loadCommands(in text: String) -> [String] { [] }
            func runs(of line: FlowLine) -> [String] { [] }
            func files(of flow: Flow, log: DrakkarLog?) -> [String: FlowPluginFile] {
                ["all.txt": FlowPluginFile(data: Data(flow.lines.map(\.text).joined(separator: "|").utf8))]
            }
        }

        @Test("Each agent's flow is packed its own way in its own folder")
        func eachAgentsOwnPackaging() async throws {
            let data = try LocalDisk().makeFolder(named: "flow-plugins-data")
            defer { try? FileManager.default.removeItem(at: data) }
            let flow = Flow(
                slug: "work",
                name: "Work",
                lines: [
                    FlowLine(FlowPlace(kind: .skill, name: "a"), text: "One."),
                    FlowLine(FlowPlace(kind: .skill, name: "b"), text: "Two."),
                ]
            )
            let project = FlowPluginProject(root: URL(filePath: "/p/app", directoryHint: .isDirectory), flow: "work")
            let claude = Self.builder(of: .claude, dialect: ClaudeFlowDialect(), in: data)
            let fake = Self.builder(of: .fake, dialect: OneFileDialect(), in: data)
            _ = await claude.sync(flows: [flow], projects: [project])
            let linked = await fake.sync(flows: [flow], projects: [project])
            let built = try #require(linked[project.root]?.first)
            #expect(built.path(percentEncoded: false).contains("/flow-plugins/fake/built/"))
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: built.path(percentEncoded: false)) == ["all.txt"]
            )
            #expect(try String(contentsOf: built.appending(path: "all.txt"), encoding: .utf8) == "One.|Two.")
            #expect(claude.projectFolder(forProject: project.root) != fake.projectFolder(forProject: project.root))
        }
    #endif

    @Test("plugin.json names the plugin drakkar whatever the flow is called")
    func manifest() throws {
        let files = ClaudeFlowPlugin.files(of: Self.flow)
        let data = try #require(files[".claude-plugin/plugin.json"]).data
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["name"] as? String == "drakkar")
        #expect(json["version"] as? String == "1.0.0")
        #expect((json["description"] as? String)?.contains("“Work”") == true)
        #expect((json["author"] as? [String: String]) == ["name": "Drakkar"])
    }

    @Test("Skills and subagents go in as they are; lines that are off and rules do not")
    func asTheyAre() {
        let files = ClaudeFlowPlugin.files(of: Self.flow)
        #expect(files["agents/reviewer.md"]?.data == Data(Self.reviewer.utf8))
        #expect(files["skills/ship-it/SKILL.md"]?.data == Data("---\nname: ship-it\n---\nTag and push.".utf8))
        #expect(
            Set(files.keys) == [
                ".claude-plugin/plugin.json", "skills/ship-it/SKILL.md", "agents/reviewer.md", "hooks/hooks.json",
                "hooks/run-tests/hook.json", "hooks/run-tests/check.sh",
            ]
        )
    }

    @Test("A skill folder is copied whole: its files as they are, executable ones still executable")
    func skillFolder() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        var skill = FlowLine(
            FlowPlace(kind: .skill, name: "notes"),
            text: "Fill template.md.",
            files: [
                FlowLineFile(path: "scripts/collect.sh", data: Data("#!/bin/sh\n".utf8)),
                FlowLineFile(path: "template.md", data: Data("## Notes\n".utf8)),
            ]
        )
        var flow = Flow(slug: "work", name: "Work", lines: [skill])
        let folder = try await writer.build(flow).appending(path: "skills/notes")
        #expect(
            try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8).contains("Fill template.md.")
        )
        #expect(try String(contentsOf: folder.appending(path: "template.md"), encoding: .utf8) == "## Notes\n")
        #expect(permissions(of: folder.appending(path: "scripts/collect.sh")) == 0o555)

        // A file that loses its execute permission rebuilds the plugin.
        skill.files[0].executable = false
        flow.lines[0] = skill
        let other = try await writer.build(flow).appending(path: "skills/notes/scripts/collect.sh")
        #expect(permissions(of: other) == 0o444)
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
        #expect(permissions(of: before.appending(path: "hooks/run-tests/check.sh")) == 0o444)

        var changed = Self.flow
        changed.lines.removeAll { $0.kind == .hook }
        let after = try #require(await writer.sync(flows: [changed], projects: project)[root]?.first)
        #expect(after != before)
        #expect(link(of: root, by: writer)?.lastPathComponent == after.lastPathComponent)
        #expect(!exists(after.appending(path: "hooks/hooks.json")))
        #expect(
            exists(before.appending(path: "hooks/hooks.json"))
                && exists(before.appending(path: "hooks/run-tests/check.sh"))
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
        let check = folder.appending(path: "hooks/run-tests/check.sh")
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
        let shellThatNeverExecsItselfAgain = URL(filePath: "/bin/bash")
        let session = Process()
        session.executableURL = shellThatNeverExecsItselfAgain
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

    @Test("A link an earlier Drakkar made to an imported plugin goes with the next pass; the plugin's copy stays")
    func importedLinks() async throws {
        let (writer, temp) = try Self.builder()
        defer { try? FileManager.default.removeItem(at: temp) }
        let root = URL(filePath: "/Users/dev/Projects/App", directoryHint: .isDirectory)
        let copy = temp.appending(path: "imported/one", directoryHint: .isDirectory)
        let folder = writer.projectFolder(forProject: root)
        for made in [copy, folder] {
            try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "one"), withDestinationURL: copy)
        let linked = await writer.sync(flows: [Self.flow], projects: [FlowPluginProject(root: root, flow: "work")])
        #expect(linked[root]?.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["drakkar"])
        #expect(exists(copy))
    }

    @Test("A project's folder is named by its folder name and a hash of its path")
    func projectKey() {
        let root = URL(filePath: "/Users/dev/Projects/My App/", directoryHint: .isDirectory)
        // The first 6 bytes of the SHA-256 of the path without its trailing slash.
        let digest = SHA256Digest.hex(of: Data("/Users/dev/Projects/My App".utf8)).prefix(12)
        #expect(FlowPluginLayout.projectKey(for: root) == "my-app-\(digest)")
        #expect(FlowPluginLayout.plainName(of: "Claude-Tools_2") == "tools-2")
        #expect(FlowPluginLayout.plainName(of: "Проект") == "project")
        #expect(FlowPluginLayout.plainName(of: String(repeating: "a", count: 60)).count == 48)
        let named = FlowPluginLayout.projectKey(for: URL(filePath: "/p/Проект")) { _ in "proekt" }
        #expect(named.hasPrefix("proekt-"))
    }
}

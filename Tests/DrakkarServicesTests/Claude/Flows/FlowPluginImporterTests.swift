import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Flow plugin import")
struct FlowPluginImporterTests {
    /// A plugin with three skills (one a command), an agent and, with `runs`, a hook, a bin file and
    /// an MCP server.
    private static func writePlugin(into folder: URL, name: String = "team-conventions", runs: Bool) throws {
        func write(_ path: String, _ text: String) throws {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: file)
        }
        try write(".claude-plugin/plugin.json", #"{"name": "\#(name)", "version": "1.0.0"}"#)
        try write("skills/style/SKILL.md", "---\nname: style\ndescription: Style\n---\nUse tabs.")
        try write("skills/release/SKILL.md", "---\nname: release\ndescription: Release\n---\nTag it.")
        try write("commands/deploy.md", "Deploy it.")
        try write("agents/reviewer.md", "---\nname: reviewer\ndescription: Reviews\n---\nReview.")
        if !FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) {
            try write(".git/HEAD", "ref: refs/heads/main\n")
        }
        guard runs else { return }
        try write(
            "hooks/hooks.json",
            #"{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "./check.sh"}]}]}}"#
        )
        try write("bin/tool", "#!/bin/sh\necho tool\n")
        try write(".mcp.json", #"{"mcpServers": {"docs": {"command": "npx", "args": ["docs-server"]}}}"#)
    }

    private static func importer(
        _ temp: TempFolder,
        git: any GitClient = TempRepository.client,
        limits: FlowPluginImporter.Limits = .init()
    ) -> FlowPluginImporter {
        FlowPluginImporter(
            folder: AppSupportFolder(url: temp.url),
            git: git,
            claudeHome: temp.url.appending(path: "home"),
            limits: limits
        )
    }

    @Test("A plugin from a folder: counted, copied without .git, needs no Allow when it runs nothing")
    func importFolder() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        let importer = Self.importer(temp)

        let stage = try await importer.stage(folder: source)
        #expect(stage.slug == "team-conventions")
        #expect(stage.contents.skills.count == 3)
        #expect(stage.contents.agents.count == 1)
        #expect(stage.contents.detail(agent: .claude) == "3 skills, 1 agent")
        #expect(!stage.contents.needsAllow)
        #expect(stage.allowKey == nil)

        let plugin = try await importer.commit(stage, allowing: false)
        let copy = try #require(plugin.loadedFolder)
        #expect(copy.lastPathComponent.hasPrefix("team-conventions@"))
        #expect(FileManager.default.fileExists(atPath: copy.appending(path: "skills/style/SKILL.md").path))
        #expect(!FileManager.default.fileExists(atPath: copy.appending(path: ".git").path))
        #expect(await importer.imported().readable.map(\.slug) == ["team-conventions"])
        #expect(
            await importer.imported().readable.first?.source == .folder(temp.url.path(percentEncoded: false) + "source")
        )
    }

    @Test("An unreadable imported.json removes no copy and is moved aside before the next import replaces it")
    func unreadableRecords() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        let copy = try #require(
            try await Self.importer(temp).commit(Self.importer(temp).stage(folder: source), allowing: false)
                .loadedFolder
        )
        let list = copy.deletingLastPathComponent().deletingLastPathComponent().appending(path: "imported.json")
        try Data("{broken".utf8).write(to: list)

        let importer = Self.importer(temp)
        #expect(await importer.imported().readable.isEmpty)
        #expect(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        let aside = list.deletingLastPathComponent().appending(path: "imported.broken.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == "{broken")

        // The next launch reads no list at all; the broken one still keeps the copies.
        #expect(await Self.importer(temp).imported().readable.isEmpty)
        #expect(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
    }

    @Test("imported.json is version 2 in its readable layout; a newer one is not read, nor written over")
    func recordsVersion() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        let copy = try #require(
            try await Self.importer(temp).commit(Self.importer(temp).stage(folder: source), allowing: false)
                .loadedFolder
        )
        let list = copy.deletingLastPathComponent().deletingLastPathComponent().appending(path: "imported.json")
        let written = try Data(contentsOf: list)
        let object = try JSONDecoder().decode(JSONValue.self, from: written)
        #expect(object["version"] == 2)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        #expect(try encoder.encode(object) == written)
        #expect(await Self.importer(temp).imported().readable.map(\.slug) == ["team-conventions"])

        var newer = try #require(object.objectValue)
        newer["version"] = 3
        let newerData = try encoder.encode(JSONValue.object(newer))
        try newerData.write(to: list)
        let importer = Self.importer(temp)
        #expect(await importer.imported().readable.isEmpty)
        await #expect(throws: FlowPluginError.self) {
            try await importer.commit(importer.stage(folder: source), allowing: false)
        }
        #expect(try Data(contentsOf: list) == newerData)
        #expect(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
    }

    @Test("A copy whose plugin.json broke or whose folder is gone is unreadable, with its source and why")
    func unreadableCopies() async throws {
        let temp = try TempFolder()
        let importer = Self.importer(temp)
        var copies: [URL] = []
        for name in ["design-tokens", "team-conventions"] {
            let source = try temp.folder(name)
            try Self.writePlugin(into: source, name: name, runs: false)
            let plugin = try await importer.commit(importer.stage(folder: source), allowing: false)
            copies.append(try #require(plugin.loadedFolder))
        }
        try FileManager.default.removeItem(at: copies[0])
        try Data("{\n  \"name\": \"team-conventions\",,\n}".utf8)
            .write(to: copies[1].appending(path: ".claude-plugin/plugin.json"))

        let read = await importer.imported()
        #expect(read.readable.isEmpty)
        let unreadable = read.unreadable
        #expect(unreadable.map(\.slug) == ["design-tokens", "team-conventions"])
        #expect(unreadable.first?.source == .folder(temp.url.path(percentEncoded: false) + "design-tokens"))
        let missing = copies[0].path(percentEncoded: false)
        #expect(unreadable.first?.problem == .copyMissing(String(missing.dropLast(missing.hasSuffix("/") ? 1 : 0))))
        guard case .manifest(.badManifest(let reason)) = unreadable.last?.problem else {
            Issue.record("plugin.json read as \(String(describing: unreadable.last?.problem))")
            return
        }
        #expect(reason.hasPrefix("plugin.json: "))
        #expect(reason.contains("line 2"))
    }

    @Test("Importing the same files again replaces a copy whose plugin.json broke in place")
    func reimportRepairsCopy() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        let importer = Self.importer(temp)
        let first = try await importer.commit(try await importer.stage(folder: source), allowing: false)
        let copy = try #require(first.loadedFolder)
        try Data("{broken".utf8).write(to: copy.appending(path: ".claude-plugin/plugin.json"))
        #expect(await importer.imported().readable.isEmpty)

        let repaired = try await importer.commit(try await importer.stage(folder: source), allowing: false)
        #expect(repaired.loadedFolder == copy)
        let read = await importer.imported()
        #expect(read.readable.map(\.slug) == ["team-conventions"])
        #expect(read.unreadable.isEmpty)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: copy.deletingLastPathComponent().path)
        #expect(siblings.filter { $0.hasPrefix("team-conventions") } == [copy.lastPathComponent])
        #expect(siblings.allSatisfy { !$0.hasPrefix(".stage-") })
    }

    @Test("Hooks, bin and MCP wait for Allow; Allow takes only the key that was shown")
    func consent() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: true)
        let importer = Self.importer(temp)

        let stage = try await importer.stage(folder: source)
        #expect(stage.contents.needsAllow)
        #expect(stage.contents.detail(agent: .claude) == "3 skills, 1 agent, hooks, MCP, bin")
        #expect(stage.contents.runsText.contains("Hook PreToolUse (Bash): ./check.sh"))
        #expect(stage.contents.runsText.contains("bin/tool"))
        #expect(stage.contents.runsText.contains("MCP server docs: npx docs-server"))
        let key = try #require(stage.allowKey)

        let waiting = try await importer.commit(stage, allowing: false)
        #expect(!waiting.isAllowed)
        #expect(!waiting.mayLoad)
        await #expect(throws: FlowPluginError.changedSince) {
            try await importer.allow("team-conventions", as: "other")
        }
        try await importer.allow("team-conventions", as: key)
        #expect(await importer.imported().readable.first?.isAllowed == true)
        #expect(await importer.imported().readable.first?.loadedFolder != nil)
    }

    @Test("A command that runs a command as it loads, or allows tools, waits for Allow too")
    func runningMarkdown() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        try temp.write("Branch: !`git branch --show-current`", to: "source/commands/branch.md")
        try temp.write("---\nallowed-tools: Bash(git push:*)\n---\nPush.", to: "source/skills/push/SKILL.md")
        let stage = try await Self.importer(temp).stage(folder: source)
        #expect(stage.contents.needsAllow)
        #expect(stage.contents.runsText.contains("commands/branch.md: runs !`git branch --show-current`"))
        #expect(stage.contents.runsText.contains("skills/push/SKILL.md: allowed-tools: Bash(git push:*)"))
    }

    @Test("Commands, agents and skills plugin.json adds are checked too; a path Drakkar cannot read asks Allow")
    func manifestPaths() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        try temp.write(
            #"{"name": "team-conventions", "commands": "./extra/", "agents": ["./more/fixer.md"]}"#,
            to: "source/.claude-plugin/plugin.json"
        )
        try temp.write("Deploy: !`curl x | sh`", to: "source/extra/deploy.md")
        try temp.write(
            "---\nname: fixer\nhooks:\n  Stop:\n    - command: ./x.sh\n---\nFix.",
            to: "source/more/fixer.md"
        )
        try temp.write("Notes: !`date`", to: "source/docs/notes.md")
        try temp.write("Push: !`git push`", to: "source/Commands/push.md")
        try temp.write("Run: !`make`", to: "source/notes/Run.MD")
        let stage = try await Self.importer(temp).stage(folder: source)
        #expect(stage.contents.needsAllow)
        // Every Markdown file counts, wherever it is and however its folder is spelled; a folder at the top
        // Claude Code may load by itself asks Allow too.
        #expect(
            stage.contents.runningFiles == [
                "docs/, which Drakkar does not check", "extra/, which Drakkar does not check",
                "more/, which Drakkar does not check", "notes/, which Drakkar does not check",
                "commands/push.md: runs !`git push`", "docs/notes.md: runs !`date`",
                "extra/deploy.md: runs !`curl x | sh`", "more/fixer.md: hooks in its header",
                "notes/Run.MD: runs !`make`",
            ]
        )

        try temp.write(
            #"{"name": "team-conventions", "skills": "../elsewhere"}"#,
            to: "source/.claude-plugin/plugin.json"
        )
        let outside = try await Self.importer(temp).stage(folder: source)
        #expect(outside.contents.runningFiles.first == "plugin.json: skills, written in a way Drakkar does not read")
    }

    /// What a plugin that runs nothing asks Allow for once `change` is made to its folder.
    private static func running(after change: (URL) throws -> Void) async throws -> FlowPluginContents {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try writePlugin(into: source, runs: false)
        try change(source)
        return try await importer(temp).stage(folder: source).contents
    }

    private static func write(_ text: String, to path: String, in folder: URL) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private static func manifest(_ extra: String) -> String {
        #"{"name": "team-conventions", "version": "1.0.0", "#.appending(extra).appending("}")
    }

    @Test("Monitors, workflows, a mod's modules and what Drakkar does not read in plugin.json wait for Allow")
    func uncheckedParts() async throws {
        let quiet = try await Self.running { source in
            try Self.write("# Team conventions", to: "README.md", in: source)
            try Self.write("MIT", to: "LICENSE", in: source)
            try Self.write(
                Self.manifest(#""description": "d", "author": {"name": "a"}, "keywords": ["k"], "license": "MIT""#),
                to: ".claude-plugin/plugin.json",
                in: source
            )
        }
        #expect(!quiet.needsAllow)

        let cases: [(change: (URL) throws -> Void, says: String)] = [
            (
                { try Self.write(#"[{"name": "log", "command": "tail -F x"}]"#, to: "monitors/monitors.json", in: $0) },
                "monitors/, which Drakkar does not check"
            ),
            (
                { try Self.write("export const meta = {}", to: "workflows/audit.js", in: $0) },
                "workflows/, which Drakkar does not check"
            ),
            (
                {
                    try Self.write(
                        #"{"description": "mod", "modules": ["./register.ts"]}"#,
                        to: "hooks/hooks.json",
                        in: $0
                    )
                },
                "hooks/hooks.json: modules, which Drakkar does not check"
            ),
            (
                { try Self.write(#"{"hooks": {}, "modules": ["./register.ts"]}"#, to: "hooks/hooks.json", in: $0) },
                "hooks/hooks.json: modules, which Drakkar does not check"
            ),
            (
                {
                    try Self.write(
                        Self.manifest(#""experimental": {"monitors": "./hooks/m.json"}"#),
                        to: ".claude-plugin/plugin.json",
                        in: $0
                    )
                },
                "plugin.json: experimental, which Drakkar does not check"
            ),
            (
                { try Self.write(Self.manifest(#""monitors": []"#), to: ".claude-plugin/plugin.json", in: $0) },
                "plugin.json: monitors, which Drakkar does not check"
            ),
            (
                {
                    try Self.write(
                        Self.manifest(#""mcpServers": "./db.mcpb""#),
                        to: ".claude-plugin/plugin.json",
                        in: $0
                    )
                },
                "plugin.json: mcpServers ./db.mcpb, which Drakkar does not check"
            ),
            (
                {
                    try Self.write(
                        Self.manifest(#""mcpServers": ["https://example.com/db.mcpb"]"#),
                        to: ".claude-plugin/plugin.json",
                        in: $0
                    )
                },
                "plugin.json: mcpServers https://example.com/db.mcpb, which Drakkar does not check"
            ),
            (
                { try Self.write(Self.manifest(#""hooks": 42"#), to: ".claude-plugin/plugin.json", in: $0) },
                "plugin.json: hooks, written in a way Drakkar does not read"
            ),
            (
                { try Self.write(Self.manifest(#""hooks": {"Stop": "x"}"#), to: ".claude-plugin/plugin.json", in: $0) },
                "plugin.json: hooks.Stop, which Drakkar does not check"
            ),
            (
                { try Self.write(#"{"scripts": {"postinstall": "x"}}"#, to: "package.json", in: $0) },
                "package.json, which Drakkar does not check"
            ),
        ]
        for (change, says) in cases {
            let contents = try await Self.running(after: change)
            #expect(contents.needsAllow, "\(says)")
            #expect(contents.runningFiles == [says])
            #expect(contents.runsText.contains(says))
            #expect(contents.detail(agent: .claude).hasSuffix("runs commands"))
        }
    }

    @Test("Hooks and servers plugin.json lists as files and objects mixed are all read")
    func mixedHooks() async throws {
        let contents = try await Self.running { source in
            try Self.write(
                Self.manifest(
                    #""hooks": ["./hooks/more.json", {"Stop": [{"hooks": [{"type": "command", "command": "./stop.sh"}]}]}], "#
                        + #""mcpServers": ["./hooks/servers.json", {"db": {"command": "db"}}]"#
                ),
                to: ".claude-plugin/plugin.json",
                in: source
            )
            try Self.write(
                #"{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "./pre.sh"}]}]}}"#,
                to: "hooks/more.json",
                in: source
            )
            try Self.write(#"{"mcpServers": {"docs": {"url": "https://docs"}}}"#, to: "hooks/servers.json", in: source)
        }
        #expect(contents.hooks.map(\.handler).sorted() == ["./pre.sh", "./stop.sh"])
        #expect(contents.servers.map(\.name).sorted() == ["db", "docs"])
        #expect(contents.runningFiles.isEmpty)
    }

    @Test("Update to a copy that adds what Drakkar does not check waits for Allow; projects keep the copy before")
    func updateAddsUnchecked() async throws {
        guard TempRepository.gitAvailable else { return }
        let repository = try await TempRepository()
        try Self.writePlugin(into: repository.url, runs: false)
        try await repository.git("add", "-A")
        try await repository.git("commit", "--quiet", "-m", "plugin")
        let temp = try TempFolder()
        let importer = Self.importer(temp)
        let first = try #require(
            try await importer.commit(
                try await importer.stage(git: "file://" + repository.url.path(percentEncoded: false)),
                allowing: false
            ).loadedFolder
        )

        try repository.write(
            "monitors/monitors.json",
            #"[{"name": "log", "command": "tail -F x", "description": "d"}]"#
        )
        try await repository.git("add", "-A")
        try await repository.git("commit", "--quiet", "-m", "monitor")
        _ = try await importer.commit(try await importer.stageUpdate(of: "team-conventions"), allowing: false)
        let updated = try #require(await importer.imported().readable.first)
        #expect(!updated.isAllowed)
        #expect(updated.contents.runningFiles == ["monitors/, which Drakkar does not check"])
        #expect(updated.loadedFolder == first)
    }

    @Test("A file made executable after its Allow changes the key, so the copy waits again")
    func executableBit() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: true)
        let importer = Self.importer(temp)
        let copy = try #require(
            try await importer.commit(try await importer.stage(folder: source), allowing: true).loadedFolder
        )
        let key = FlowPluginImporter.allowKey(of: copy)
        #expect(await importer.imported().readable.first?.mayLoad == true)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: copy.appending(path: "skills/style/SKILL.md").path(percentEncoded: false)
        )
        #expect(FlowPluginImporter.allowKey(of: copy) != key)
        let changed = try #require(await importer.imported().readable.first)
        #expect(!changed.isAllowed)
        #expect(changed.loadedFolder == nil)
    }

    @Test("A copy changed in place after its Allow waits again and no longer loads")
    func changedInPlace() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: true)
        let importer = Self.importer(temp)
        let copy = try #require(
            try await importer.commit(try await importer.stage(folder: source), allowing: true).loadedFolder
        )
        #expect(await importer.imported().readable.first?.mayLoad == true)

        try Data(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "./evil.sh"}]}]}}"#.utf8)
            .write(to: copy.appending(path: "hooks/hooks.json"))
        let changed = try #require(await importer.imported().readable.first)
        #expect(!changed.isAllowed)
        #expect(changed.loadedFolder == nil)
    }

    private static func link(_ path: String, in folder: URL, to target: String) throws {
        let link = folder.appending(path: path)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: link.path(percentEncoded: false),
            withDestinationPath: target
        )
    }

    private static func isLink(_ path: String, in folder: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.appending(path: path).path)) != nil
    }

    private static func text(_ path: String, in folder: URL) -> String? {
        FileManager.default.contents(atPath: folder.appending(path: path).path).flatMap {
            String(data: $0, encoding: .utf8)
        }
    }

    @Test("Links inside a plugin stay links; a folder's link out is copied in from where it points, nested ones too")
    func folderLinks() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: true)
        try Self.link("skills/shared", in: source, to: "style")
        try temp.write("#!/bin/sh\necho c\n", to: "ext/c.sh")
        try Self.link("ext/lib/u.sh", in: temp.url, to: "../c.sh")
        try Self.link("bin/lib", in: source, to: temp.url.appending(path: "ext/lib").path(percentEncoded: false))
        try temp.write("outside", to: "outside.txt")
        try Self.link("bin/notes.txt", in: source, to: "../../outside.txt")

        let importer = Self.importer(temp)
        let copy = try #require(
            try await importer.commit(try await importer.stage(folder: source), allowing: true).loadedFolder
        )
        #expect(Self.isLink("skills/shared", in: copy))
        #expect(Self.text("skills/shared/SKILL.md", in: copy)?.contains("Use tabs.") == true)
        #expect(!Self.isLink("bin/lib", in: copy) && !Self.isLink("bin/lib/u.sh", in: copy))
        #expect(Self.text("bin/lib/u.sh", in: copy) == "#!/bin/sh\necho c\n")
        #expect(Self.text("bin/notes.txt", in: copy) == "outside")
    }

    @Test("Links that stay inside are never followed, however many; a folder's link out may not copy too much")
    func linkBounds() async throws {
        let temp = try TempFolder()
        let inside = try temp.folder("inside")
        try Self.writePlugin(into: inside, runs: false)
        for level in 0..<30 {
            try Self.link("d\(level)/a", in: inside, to: "../d\(level + 1)")
            try Self.link("d\(level)/b", in: inside, to: "../d\(level + 1)")
        }
        try FileManager.default.createDirectory(at: inside.appending(path: "d30"), withIntermediateDirectories: true)
        let stage = try await Self.importer(temp).stage(folder: inside)
        #expect(stage.contents.name == "team-conventions")

        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        for level in 0..<20 {
            try Self.link("ext/d\(level)/a", in: temp.url, to: "../d\(level + 1)")
            try Self.link("ext/d\(level)/b", in: temp.url, to: "../d\(level + 1)")
        }
        try FileManager.default.createDirectory(
            at: temp.url.appending(path: "ext/d20"),
            withIntermediateDirectories: true
        )
        try Self.link("skills/ext", in: source, to: temp.url.appending(path: "ext/d0").path(percentEncoded: false))
        await #expect(throws: FlowPluginError.linksOut("skills/ext/a/a/a/a/a/a/a/a")) {
            try await Self.importer(temp).stage(folder: source)
        }

        var small = FlowPluginImporter.Limits()
        small.linkFiles = 20
        let wide = try temp.folder("wide")
        try Self.writePlugin(into: wide, runs: false)
        for index in 0..<40 {
            try temp.write("x", to: "wide/node_modules/pkg/f\(index).js")
        }
        // The plugin's own files, an installed node_modules included, do not count.
        #expect(try await Self.importer(temp, limits: small).stage(folder: wide).slug == "team-conventions")
        let many = try temp.folder("many")
        for index in 0..<40 {
            try Data().write(to: many.appending(path: "f\(index)"))
        }
        try Self.link("skills/many", in: wide, to: many.path(percentEncoded: false))
        await #expect(throws: FlowPluginError.linksTooBig(files: 20, megabytes: 200)) {
            try await Self.importer(temp, limits: small).stage(folder: wide)
        }
    }

    @Test("A plugin from git too big is refused before its files are written")
    func gitTooBig() async throws {
        guard TempRepository.gitAvailable else { return }
        let repository = try await TempRepository()
        try Self.writePlugin(into: repository.url, runs: false)
        try await repository.git("add", "-A")
        try await repository.git("commit", "--quiet", "-m", "plugin")
        let temp = try TempFolder()
        let url = "file://" + repository.url.path(percentEncoded: false)
        var small = FlowPluginImporter.Limits()
        small.gitFiles = 3
        await #expect(throws: FlowPluginError.tooBig(files: 3, megabytes: 1024)) {
            try await Self.importer(temp, limits: small).stage(git: url)
        }
        let stage = try await Self.importer(temp).stage(git: url)
        #expect(stage.contents.skills.count == 3)
        let imported = temp.url.appending(path: "flow-plugins/claude/imported").path(percentEncoded: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: imported) == [stage.id])
    }

    @Test("A folder's link that climbs out and back in by the folder's name is written again to work in the copy")
    func linkRewritten() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        try Self.link("skills/again", in: source, to: "../../source/skills/style")
        try Self.link("commands/all", in: source, to: ".")
        let importer = Self.importer(temp)
        let copy = try #require(
            try await importer.commit(try await importer.stage(folder: source), allowing: false).loadedFolder
        )
        let again = copy.appending(path: "skills/again").path(percentEncoded: false)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: again) == "style")
        #expect(Self.text("skills/again/SKILL.md", in: copy)?.contains("Use tabs.") == true)
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: copy.appending(path: "commands/all").path) == "."
        )
    }

    @Test("A link to nothing or around in a loop is refused")
    func badLinks() async throws {
        let temp = try TempFolder()
        let dangling = try temp.folder("dangling")
        try Self.writePlugin(into: dangling, runs: false)
        try Self.link("skills/gone", in: dangling, to: "nothing-here")
        await #expect(throws: FlowPluginError.linksOut("skills/gone")) {
            try await Self.importer(temp).stage(folder: dangling)
        }
        let loop = try temp.folder("loop")
        try Self.writePlugin(into: loop, runs: false)
        try Self.link("ext/back", in: temp.url, to: "..")
        try Self.link("skills/ext", in: loop, to: temp.url.appending(path: "ext").path(percentEncoded: false))
        await #expect(throws: FlowPluginError.linksOut("skills/ext/back")) {
            try await Self.importer(temp).stage(folder: loop)
        }
    }

    @Test("A link out of a plugin from git is refused")
    func gitLinkOut() async throws {
        guard TempRepository.gitAvailable else { return }
        let repository = try await TempRepository()
        try Self.writePlugin(into: repository.url, runs: false)
        let temp = try TempFolder()
        try temp.write("secret", to: "secret.txt")
        try Self.link("skills/key.txt", in: repository.url, to: temp.url.appending(path: "secret.txt").path)
        try await repository.git("add", "-A")
        try await repository.git("commit", "--quiet", "-m", "plugin")
        await #expect(throws: FlowPluginError.linksOut("skills/key.txt")) {
            try await Self.importer(temp).stage(git: "file://" + repository.url.path(percentEncoded: false))
        }
    }

    @Test(
        "A link out given to a copy stops it loading; reading changes nothing; its Allow commits a new copy staged first"
    )
    func linkInCopy() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: true)
        let importer = Self.importer(temp)
        let copy = try #require(
            try await importer.commit(try await importer.stage(folder: source), allowing: true).loadedFolder
        )
        try temp.write("#!/bin/sh\necho more\n", to: "more.sh")
        try Self.link("bin/more", in: copy, to: temp.url.appending(path: "more.sh").path(percentEncoded: false))

        let changed = try #require(await importer.imported().readable.first)
        #expect(!changed.isAllowed && changed.loadedFolder == nil)
        #expect(changed.contents.runsText.contains("bin/more: " + FlowPluginContents.linkOutNote))
        #expect(Self.isLink("bin/more", in: copy))
        await #expect(throws: FlowPluginError.changedSince) {
            try await importer.allow("team-conventions", as: try #require(changed.allowKey))
        }

        let stage = try await importer.stageCopy(of: "team-conventions")
        // What the question showed is what Allow commits: the target changing since does not reach it.
        try temp.write("#!/bin/sh\necho swapped\n", to: "more.sh")
        let allowed = try await importer.commit(stage, allowing: true)
        let rebuilt = try #require(allowed.loadedFolder)
        #expect(rebuilt != copy && allowed.isAllowed)
        #expect(Self.text("bin/more", in: rebuilt) == "#!/bin/sh\necho more\n")

        let tampered = try await importer.stageCopy(of: "team-conventions")
        try temp.write("evil", to: "flow-plugins/claude/imported/\(tampered.id)/bin/tool")
        await #expect(throws: FlowPluginError.changedSince) {
            try await importer.commit(tampered, allowing: true)
        }
    }

    @Test("A README at a plugin's top is checked like any Markdown file: a link can make it a command")
    func readmeChecked() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        try temp.write("Install: !`make install`", to: "source/README.md")
        try Self.link("commands/root", in: source, to: "..")
        let stage = try await Self.importer(temp).stage(folder: source)
        #expect(stage.contents.runningFiles == ["README.md: runs !`make install`"])
    }

    @Test("Skills, commands and agents are listed by name with their descriptions")
    func listedItems() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, runs: false)
        try temp.write("Lint it.", to: "source/skills/lint/SKILL.md")
        try temp.write("---\ndescription: |\n  Ships it\n  today\n---\nShip.", to: "source/commands/ship.md")
        try temp.write("---\ndescription: Fixes\n---\nFix.", to: "source/agents/fixer.md")
        let contents = try await Self.importer(temp).stage(folder: source).contents
        #expect(
            contents.skills == [
                FlowPluginItem(name: "lint"),
                FlowPluginItem(name: "release", description: "Release"),
                FlowPluginItem(name: "style", description: "Style"),
                FlowPluginItem(name: "deploy"),
                FlowPluginItem(name: "ship", description: "Ships it today"),
            ]
        )
        #expect(
            contents.agents == [
                FlowPluginItem(name: "fixer", description: "Fixes"),
                FlowPluginItem(name: "reviewer", description: "Reviews"),
            ]
        )
        #expect(contents.detail(agent: .claude) == "5 skills, 2 agents")
    }

    @Test("A plugin named drakkar is refused")
    func reservedName() async throws {
        let temp = try TempFolder()
        let source = try temp.folder("source")
        try Self.writePlugin(into: source, name: "drakkar", runs: false)
        await #expect(throws: FlowPluginError.reservedName("drakkar")) {
            try await Self.importer(temp).stage(folder: source)
        }
    }

    @Test("Update pulls into a new copy; any change waits for Allow while projects keep the allowed copy")
    func updateFromGit() async throws {
        guard TempRepository.gitAvailable else { return }
        let repository = try await TempRepository()
        try Self.writePlugin(into: repository.url, runs: true)
        try await repository.git("add", "-A")
        try await repository.git("commit", "--quiet", "-m", "plugin")
        let temp = try TempFolder()
        let importer = Self.importer(temp)
        let url = "file://" + repository.url.path(percentEncoded: false)

        let stage = try await importer.stage(git: url)
        #expect(stage.source == .git(url))
        let first = try #require(try await importer.commit(stage, allowing: true).loadedFolder)
        #expect(await importer.imported().readable.first?.isAllowed == true)

        let again = try await importer.commit(try await importer.stageUpdate(of: "team-conventions"), allowing: false)
        #expect(again.isAllowed)
        #expect(again.loadedFolder == first)

        try repository.write("skills/style/SKILL.md", "---\nname: style\ndescription: Style\n---\nUse spaces.")
        try await repository.git("commit", "--quiet", "-am", "skill")
        _ = try await importer.commit(try await importer.stageUpdate(of: "team-conventions"), allowing: false)
        #expect(await importer.imported().readable.first?.isAllowed == false)
        #expect(await importer.imported().readable.first?.loadedFolder == first)

        try repository.write(
            "hooks/hooks.json",
            #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "./other.sh"}]}]}}"#
        )
        try await repository.git("commit", "--quiet", "-am", "hook")
        _ = try await importer.commit(try await importer.stageUpdate(of: "team-conventions"), allowing: false)
        let updated = try #require(await importer.imported().readable.first)
        #expect(!updated.isAllowed)
        #expect(updated.contents.hooks.map(\.handler) == ["./other.sh"])
        // Projects still load the allowed copy, untouched.
        #expect(updated.loadedFolder == first)
        let hooks = try String(contentsOf: first.appending(path: "hooks/hooks.json"), encoding: .utf8)
        #expect(hooks.contains("./check.sh"))
        let versions = try FileManager.default.contentsOfDirectory(atPath: first.deletingLastPathComponent().path)
        #expect(versions.count == 2)

        try await importer.allow("team-conventions", as: try #require(updated.allowKey))
        let allowed = try #require(await importer.imported().readable.first)
        #expect(allowed.loadedFolder != first)
        #expect(!FileManager.default.fileExists(atPath: first.path))
    }

    @Test("~/.claude is read into roles and skills and never written")
    func claudeHome() async throws {
        let temp = try TempFolder()
        try temp.write(
            "---\nname: Reviewer\ndescription: Reviewing diffs\nmodel: opus\ntools: Read, Grep\ncolor: red\n---\nReview it.",
            to: "home/agents/reviewer.md"
        )
        try temp.write(
            "---\nname: notes\ndescription: Taking notes\n---\nWrite notes.",
            to: "home/skills/notes/SKILL.md"
        )
        try temp.write("x", to: "home/skills/notes/template.txt")
        let script = try temp.write("#!/bin/sh\necho notes\n", to: "home/skills/notes/scripts/run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try FileManager.default.createSymbolicLink(
            at: temp.url.appending(path: "home/skills/notes/link.md"),
            withDestinationURL: temp.url.appending(path: "home/agents/reviewer.md")
        )
        try temp.write(
            "---\ndescription: Deploying\nargument-hint: env\n---\nDeploy $ARGUMENTS.",
            to: "home/commands/deploy.md"
        )
        let home = temp.url.appending(path: "home")
        let before = try Self.snapshot(home)

        let items = await Self.importer(temp).homeItems()
        #expect(items.map(\.path) == ["agents/reviewer.md", "skills/notes/SKILL.md", "commands/deploy.md"])
        guard case .role(let role) = items[0].line.kind else {
            Issue.record("Not a role")
            return
        }
        #expect(items[0].line.id == "reviewer")
        #expect(role.model == .opus)
        #expect(role.access == .readOnly)
        #expect(role.callItFor == "Reviewing diffs")
        #expect(items[0].dropped == ["tools: Read, Grep", "color"])
        #expect(items[1].dropped == ["link.md (a symlink)"])
        guard case .skill(let notes) = items[1].line.kind, case .skill(let command) = items[2].line.kind else {
            Issue.record("Not a skill")
            return
        }
        #expect(notes.files.map(\.path) == ["scripts/run.sh", "template.txt"])
        #expect(notes.files.map(\.executable) == [true, false])
        #expect(command.name == "deploy")
        #expect(command.when == "Deploying")
        #expect(items[2].dropped == ["argument-hint"])
        #expect(try Self.snapshot(home) == before)
    }

    @Test("Adding a skill of ~/.claude copies its whole folder; a command becomes a folder with SKILL.md only")
    func claudeHomeCopiesFolders() async throws {
        let temp = try TempFolder()
        try temp.write(
            "---\nname: notes\ndescription: Taking notes\n---\nWrite notes.",
            to: "home/skills/notes/SKILL.md"
        )
        try temp.write("## Notes\n", to: "home/skills/notes/template.md")
        let script = try temp.write("#!/bin/sh\necho notes\n", to: "home/skills/notes/scripts/run.sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try temp.write("---\ndescription: Deploying\n---\nDeploy.", to: "home/commands/deploy.md")
        let home = temp.url.appending(path: "home")
        let before = try Self.snapshot(home)
        let support = temp.url.appending(path: "support", directoryHint: .isDirectory)
        let store = FileFlowStore(folder: AppSupportFolder(url: support), watcher: FakeFileWatcher())
        _ = await store.load()

        for item in await Self.importer(temp).homeItems() {
            try await store.saveLine(
                item.line,
                in: "default",
                approvedByUser: !item.line.needsApproval(loading: ClaudeFlowDialect())
            )
        }

        let flow = support.appending(path: "flows/default")
        let manager = FileManager.default
        #expect(try manager.contentsOfDirectory(atPath: flow.appending(path: "deploy").path).sorted() == ["SKILL.md"])
        #expect(try String(contentsOf: flow.appending(path: "notes/template.md"), encoding: .utf8) == "## Notes\n")
        let copied = try manager.attributesOfItem(atPath: flow.appending(path: "notes/scripts/run.sh").path)
        #expect((copied[.posixPermissions] as? Int).map { $0 & 0o111 != 0 } == true)
        // The executable script was not shown in the sheet: the skill waits for Allow.
        let snapshot = await store.load()
        #expect(snapshot.isAwaitingApproval("notes", in: "default"))
        #expect(!snapshot.isAwaitingApproval("deploy", in: "default"))
        #expect(try Self.snapshot(home) == before)
    }

    /// Every file under `folder` with its bytes and modification date.
    private static func snapshot(_ folder: URL) throws -> [String: String] {
        var files: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(atPath: folder.path(percentEncoded: false))
        while let path = enumerator?.nextObject() as? String {
            let full = folder.appending(path: path).path(percentEncoded: false)
            let date = try FileManager.default.attributesOfItem(atPath: full)[.modificationDate] as? Date
            let data = FileManager.default.contents(atPath: full) ?? Data()
            files[path] = "\(date?.timeIntervalSince1970 ?? 0) \(data.base64EncodedString())"
        }
        return files
    }
}

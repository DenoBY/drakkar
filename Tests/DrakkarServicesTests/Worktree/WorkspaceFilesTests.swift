import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("Workspace settings files")
struct WorkspaceFilesTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Kept local adds one .drakkar/workspace/ line to info/exclude and Committed takes it out, other lines stay")
    func exclude() async throws {
        let exclude = try folder().appending(path: "info/exclude")
        #expect(await !WorkspaceFiles.isExcluded(excludeFile: exclude))
        try await WorkspaceFiles.setExcluded(true, excludeFile: exclude)
        try await WorkspaceFiles.setExcluded(true, excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "/.drakkar/workspace/\n")
        try Data("# mine\n/.worktrees/\n.drakkar\n".utf8).write(to: exclude)
        #expect(await WorkspaceFiles.isExcluded(excludeFile: exclude))
        try await WorkspaceFiles.setExcluded(false, excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "# mine\n/.worktrees/\n")
    }

    @Test(
        "Only the exact /.drakkar/workspace/ line Drakkar writes is removed; the user's own .drakkar lines stay and count"
    )
    func drakkarLineOnly() async throws {
        let exclude = try folder().appending(path: "info/exclude")
        try FileManager.default.createDirectory(
            at: exclude.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("# mine\n/.drakkar/workspace/\n.drakkar/workspace/\n".utf8).write(to: exclude)
        #expect(await WorkspaceFiles.hasOwnDrakkarLine(excludeFile: exclude))
        try await WorkspaceFiles.removeDrakkarLine(excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "# mine\n.drakkar/workspace/\n")

        try Data("/.drakkar/workspace/\n".utf8).write(to: exclude)
        #expect(await !WorkspaceFiles.hasOwnDrakkarLine(excludeFile: exclude))
    }

    @Test(
        "The line hides .drakkar/workspace/ from git and nothing else of .drakkar/",
        .enabled(if: TempRepository.gitAvailable, "git is not installed")
    )
    func excludeLineHidesOnlyWorkspaceFolder() async throws {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write(".drakkar/workspace/setup.sh", "setup\n")
        try repo.write(".drakkar/automations/PROMPT.md", "prompt\n")
        try await WorkspaceFiles.setExcluded(true, excludeFile: repo.url.appending(path: ".git/info/exclude"))
        let seen = try await repo.git("ls-files", "--others", "--exclude-standard")
        #expect(seen.split(separator: "\n") == [".drakkar/automations/PROMPT.md"])
    }

    @Test("A line naming the whole .drakkar is the user's: it counts and stays, and Drakkar writes none of its own")
    func wholeFolderLineIsTheUsers() async throws {
        let exclude = try folder().appending(path: "exclude")
        try Data("/.drakkar/\n".utf8).write(to: exclude)
        #expect(await WorkspaceFiles.isExcluded(excludeFile: exclude))
        #expect(await WorkspaceFiles.hasOwnDrakkarLine(excludeFile: exclude))
        try await WorkspaceFiles.setExcluded(true, excludeFile: exclude)
        try await WorkspaceFiles.removeDrakkarLine(excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "/.drakkar/\n")
    }

    @Test(
        "A path written to info/exclude names only itself, whatever its characters, once; git ignores it",
        .enabled(if: TempRepository.gitAvailable, "git is not installed")
    )
    func excludePathEscapes() async throws {
        let repo = try await TempRepository()
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        let names = ["app/[slug]/x.local.ts", "a*b?c", #"back\slash"#, "#hash", "!bang", "tail  "]
        for name in names + ["app/s/x.local.ts", "abbbc"] { try repo.write(name, "x\n") }
        let exclude = repo.url.appending(path: ".git/info/exclude")
        try Data("# mine\n".utf8).write(to: exclude)
        for name in names + names { try await WorkspaceFiles.excludePath(name, excludeFile: exclude) }

        let written = [
            "# mine", #"/app/\[slug]/x.local.ts"#, #"/a\*b\?c"#, #"/back\\slash"#, ##"/\#hash"##, #"/\!bang"#,
            #"/tail\ \ "#,
        ]
        #expect(try String(contentsOf: exclude, encoding: .utf8) == written.joined(separator: "\n") + "\n")
        let seen = try await repo.git("ls-files", "--others", "--exclude-standard")
        #expect(seen.split(separator: "\n").sorted() == ["abbbc", "app/s/x.local.ts"])
    }

    @Test("A path with a line break is not written to info/exclude")
    func excludePathLineBreak() async throws {
        let exclude = try folder().appending(path: "info/exclude")
        await #expect(throws: WorkspaceFilesError.self) {
            try await WorkspaceFiles.excludePath("a\nb", excludeFile: exclude)
        }
        #expect(!FileManager.default.fileExists(atPath: exclude.path(percentEncoded: false)))
    }

    @Test("An edit of info/exclude after its repository was deleted fails and brings no folder back")
    func excludeOfDeletedRepository() async throws {
        let base = try folder()
        let repository = base.appending(path: "api", directoryHint: .isDirectory)
        // Git named the file while the repository was there; it was deleted before the edit.
        let exclude = repository.appending(path: ".git/info/exclude")
        await #expect(throws: WorkspaceFilesError.self) {
            try await WorkspaceFiles.excludeAgentCopyFolders(of: AgentAdapters.registry, excludeFile: exclude)
        }
        #expect(!FileManager.default.fileExists(atPath: repository.path(percentEncoded: false)))

        // A git directory without `info` gets one.
        let gitDirectory = exclude.deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.createDirectory(at: gitDirectory, withIntermediateDirectories: true)
        try await WorkspaceFiles.excludeAgentCopyFolders(of: AgentAdapters.registry, excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "/.claude/worktrees/\n")
    }

    @Test("Edits of info/exclude made at once all land, one after another")
    func excludeEditsInTurn() async throws {
        let exclude = try folder().appending(path: "info/exclude")
        let folders = (1...30).map { "f\($0)" }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for name in folders {
                group.addTask { try await WorkspaceFiles.excludeFolder(name, excludeFile: exclude) }
            }
            group.addTask { try await WorkspaceFiles.setExcluded(true, excludeFile: exclude) }
            group.addTask {
                try await WorkspaceFiles.excludeAgentCopyFolders(of: AgentAdapters.registry, excludeFile: exclude)
            }
            try await group.waitForAll()
        }
        let lines = Set(try String(contentsOf: exclude, encoding: .utf8).split(separator: "\n").map(String.init))
        #expect(lines == Set(folders.map { "/\($0)/" } + ["/.drakkar/workspace/", "/.claude/worktrees/"]))
    }

    @Test("The agents' worktree folder is added once to info/exclude and vanishes from git status")
    func excludeAgentCopyFolders() async throws {
        let repo = try folder()
        func git(_ arguments: String...) async throws -> String {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/git")
            process.arguments = ["-C", repo.path(percentEncoded: false)] + arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            return String(bytes: try await runToEnd(process), encoding: .utf8) ?? ""
        }
        _ = try await git("init", "-q")
        let copy = repo.appending(path: ".claude/worktrees/agent-1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: copy.appending(path: "a.txt"))
        #expect(try await git("status", "--porcelain").contains(".claude"))

        let exclude = repo.appending(path: ".git/info/exclude")
        try await WorkspaceFiles.excludeAgentCopyFolders(of: AgentAdapters.registry, excludeFile: exclude)
        try await WorkspaceFiles.excludeAgentCopyFolders(of: AgentAdapters.registry, excludeFile: exclude)
        let text = try String(contentsOf: exclude, encoding: .utf8)
        #expect(text.components(separatedBy: "/.claude/worktrees/").count == 2)
        #expect(try await git("status", "--porcelain").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: repo.appending(path: ".gitignore").path(percentEncoded: false)))
    }

    @Test("An info/exclude that cannot be read, or is not text, is left as it was")
    func excludeUnreadable() async throws {
        let exclude = try folder().appending(path: "exclude")
        let binary = Data([0x2F, 0xFF, 0xFE, 0x0A])
        try binary.write(to: exclude)
        await #expect(throws: WorkspaceFilesError.self) {
            try await WorkspaceFiles.setExcluded(true, excludeFile: exclude)
        }
        #expect(try Data(contentsOf: exclude) == binary)

        try Data("# mine\n".utf8).write(to: exclude)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000],
            ofItemAtPath: exclude.path(percentEncoded: false)
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644],
                ofItemAtPath: exclude.path(percentEncoded: false)
            )
        }
        await #expect(throws: WorkspaceFilesError.self) {
            try await WorkspaceFiles.setExcluded(true, excludeFile: exclude)
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: exclude.path(percentEncoded: false)
        )
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "# mine\n")
    }

    @Test("A symlinked info/exclude is written at its target, which keeps its permissions")
    func excludeSymlink() async throws {
        let base = try folder()
        let target = base.appending(path: "shared-exclude")
        try Data("# mine\n".utf8).write(to: target)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o640],
            ofItemAtPath: target.path(percentEncoded: false)
        )
        let link = base.appending(path: "info/exclude")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try await WorkspaceFiles.setExcluded(true, excludeFile: link)
        let pathOfLink = link.path(percentEncoded: false)
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: pathOfLink) == target.path(percentEncoded: false)
        )
        #expect(try String(contentsOf: target, encoding: .utf8) == "# mine\n/.drakkar/workspace/\n")
        let permissions = try FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))[
            .posixPermissions
        ]
        #expect((permissions as? NSNumber)?.intValue == 0o640)
    }

    @Test("A new workspace.json is written once and never overwritten")
    func createConfig() async throws {
        let project = try folder()
        let config = WorkspaceConfig(setup: "make up", teardown: nil, copy: [".env*"])
        try await WorkspaceFiles.createConfig(config, in: project)
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let written = try WorkspaceConfig.decode(Data(contentsOf: file))
        #expect(written == config)
        await #expect(throws: WorkspaceFilesError.configExists) {
            try await WorkspaceFiles.createConfig(WorkspaceConfig(setup: "other"), in: project)
        }
    }

    @Test("The full setup is written under fullSetup, read back, changed and cleared on its own")
    func fullSetupInFile() async throws {
        let project = try folder()
        let config = WorkspaceConfig(setup: "make up", fullSetup: "bash .drakkar/workspace/db-from-main.sh")
        try await WorkspaceFiles.createConfig(config, in: project)
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let created = try Data(contentsOf: file)
        let object = try #require(JSONSerialization.jsonObject(with: created) as? [String: Any])
        #expect((object["fullSetup"] as? String) == "bash .drakkar/workspace/db-from-main.sh")
        #expect(try WorkspaceConfig.decode(created) == config)

        let changed = try await WorkspaceFiles.replaceConfig(
            setup: .unchanged,
            teardown: .unchanged,
            fullSetup: .set("make full"),
            copy: .unchanged,
            in: project,
            expecting: created
        )
        #expect(try WorkspaceConfig.decode(changed) == WorkspaceConfig(setup: "make up", fullSetup: "make full"))
        let kept = try await WorkspaceFiles.replaceConfig(
            setup: .set("npm ci"),
            teardown: .unchanged,
            copy: .unchanged,
            in: project,
            expecting: changed
        )
        #expect(try WorkspaceConfig.decode(kept).fullSetup == "make full")
        let cleared = try await WorkspaceFiles.replaceConfig(
            setup: .unchanged,
            teardown: .unchanged,
            fullSetup: .clear,
            copy: .unchanged,
            in: project,
            expecting: kept
        )
        #expect(try WorkspaceConfig.decode(cleared) == WorkspaceConfig(setup: "npm ci"))
        let settings = ProjectWorkspaceSettings.read(project: project, preferences: ProjectPreferences(root: project))
        #expect(settings.fullSetup == nil)
    }

    @Test("Replacing workspace.json changes only setup, teardown and copy, other keys stay")
    func replaceConfig() async throws {
        let project = try folder()
        let file = project.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"setup": "make up", "teardown": "make down", "ports": {"web": 3000}}"#.utf8)
        try original.write(to: file)

        let written = try await WorkspaceFiles.replaceConfig(
            setup: .set("npm ci"),
            teardown: .clear,
            copy: .set(["vendor/", ".env*"]),
            in: project,
            expecting: original
        )
        #expect(try Data(contentsOf: file) == written)
        #expect(try WorkspaceConfig.decode(written) == WorkspaceConfig(setup: "npm ci", copy: ["vendor/", ".env*"]))
        let object = try #require(JSONSerialization.jsonObject(with: written) as? [String: Any])
        #expect((object["ports"] as? [String: Int]) == ["web": 3000])

        let again = try await WorkspaceFiles.replaceConfig(
            setup: .unchanged,
            teardown: .set("make down"),
            copy: .unchanged,
            in: project,
            expecting: written
        )
        #expect(
            try WorkspaceConfig.decode(again)
                == WorkspaceConfig(setup: "npm ci", teardown: "make down", copy: ["vendor/", ".env*"])
        )
    }

    @Test("Replacing creates workspace.json when no file was read and none is there")
    func replaceCreates() async throws {
        let project = try folder()
        let written = try await WorkspaceFiles.replaceConfig(
            setup: .set("make up"),
            teardown: .unchanged,
            copy: .clear,
            in: project,
            expecting: nil
        )
        let file = project.appending(path: WorkspaceConfig.relativePath)
        #expect(try Data(contentsOf: file) == written)
        #expect(try WorkspaceConfig.decode(written) == WorkspaceConfig(setup: "make up"))
    }

    @Test("A workspace.json that changed since it was read is never replaced, removed or restored")
    func changedMeanwhile() async throws {
        let project = try folder()
        let file = project.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let read = Data(#"{"setup": "make up"}"#.utf8)
        let edited = Data(#"{"setup": "make up && make seed"}"#.utf8)
        try edited.write(to: file)

        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await WorkspaceFiles.replaceConfig(
                setup: .set("npm ci"),
                teardown: .unchanged,
                copy: .unchanged,
                in: project,
                expecting: read
            )
        }
        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await WorkspaceFiles.replaceConfig(
                setup: .set("npm ci"),
                teardown: .unchanged,
                copy: .unchanged,
                in: project,
                expecting: nil
            )
        }
        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await WorkspaceFiles.removeConfig(in: project, expecting: read)
        }
        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await WorkspaceFiles.restoreConfig(nil, in: project, expecting: read)
        }
        #expect(try Data(contentsOf: file) == edited)
    }

    @Test("Of two replaces at once that read the same workspace.json, one is written and the other changed meanwhile")
    func replacesAtOnce() async throws {
        let project = try folder()
        let file = project.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let read = Data(#"{"setup": "make up"}"#.utf8)
        try read.write(to: file)

        let outcomes = await withTaskGroup(of: Result<Data, WorkspaceFilesError>.self) { group in
            for setup in ["npm ci", "yarn install"] {
                group.addTask {
                    do {
                        return .success(
                            try await WorkspaceFiles.replaceConfig(
                                setup: .set(setup),
                                teardown: .unchanged,
                                copy: .unchanged,
                                in: project,
                                expecting: read
                            )
                        )
                    } catch let error as WorkspaceFilesError {
                        return .failure(error)
                    } catch {
                        return .failure(.writeFailed(path: "", reason: String(describing: error)))
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        let written = outcomes.compactMap { try? $0.get() }
        let failures = outcomes.compactMap { outcome -> WorkspaceFilesError? in
            guard case .failure(let error) = outcome else { return nil }
            return error
        }
        #expect(written.count == 1)
        #expect(failures == [.changedMeanwhile])
        #expect(try Data(contentsOf: file) == written.first)
    }

    @Test("Removing workspace.json keeps the .drakkar/workspace/ folder and its scripts")
    func removeConfig() async throws {
        let project = try folder()
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let drakkar = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: drakkar, withIntermediateDirectories: true)
        let bytes = Data(#"{"setup": "./.drakkar/workspace/setup.sh"}"#.utf8)
        try bytes.write(to: file)
        try Data("#!/bin/sh\n".utf8).write(to: drakkar.appending(path: "setup.sh"))

        try await WorkspaceFiles.removeConfig(in: project, expecting: bytes)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: drakkar.appending(path: "setup.sh").path(percentEncoded: false)))
    }

    @Test("Undo puts back the exact bytes of workspace.json, or deletes the file a save created")
    func restoreConfig() async throws {
        let project = try folder()
        let file = project.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("{\n    \"setup\": \"make up\" // hand-written\n}".utf8)
        try original.write(to: file)
        try await WorkspaceFiles.removeConfig(in: project, expecting: original)

        try await WorkspaceFiles.restoreConfig(original, in: project, expecting: nil)
        #expect(try Data(contentsOf: file) == original)

        let other = try folder()
        let created = try await WorkspaceFiles.replaceConfig(
            setup: .set("npm ci"),
            teardown: .unchanged,
            copy: .unchanged,
            in: other,
            expecting: nil
        )
        try await WorkspaceFiles.restoreConfig(nil, in: other, expecting: created)
        let config = other.appending(path: WorkspaceConfig.relativePath).path(percentEncoded: false)
        #expect(!FileManager.default.fileExists(atPath: config))
    }

    @Test("A workspace.json that is not a JSON object, or cannot be written, is left as it was")
    func replaceFails() async throws {
        let project = try folder()
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let drakkar = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: drakkar, withIntermediateDirectories: true)
        let list = Data(#"["make up"]"#.utf8)
        try list.write(to: file)
        await #expect(throws: WorkspaceFilesError.self) {
            try await WorkspaceFiles.replaceConfig(
                setup: .set("npm ci"),
                teardown: .unchanged,
                copy: .unchanged,
                in: project,
                expecting: list
            )
        }
        #expect(try Data(contentsOf: file) == list)

        let bytes = Data(#"{"setup": "make up"}"#.utf8)
        try bytes.write(to: file)
        let path = drakkar.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        let error = await #expect(throws: WorkspaceFilesError.self) {
            try await WorkspaceFiles.replaceConfig(
                setup: .set("npm ci"),
                teardown: .unchanged,
                copy: .unchanged,
                in: project,
                expecting: bytes
            )
        }
        guard case .writeFailed = error else {
            Issue.record("Expected writeFailed, got \(String(describing: error))")
            return
        }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test("Copy patterns show how many root files a glob finds, folders and missing paths")
    func preview() async throws {
        let project = try folder()
        let manager = FileManager.default
        for name in [".env", ".env.local", "README.md"] {
            manager.createFile(atPath: project.appending(path: name).path(percentEncoded: false), contents: nil)
        }
        try manager.createDirectory(at: project.appending(path: "node_modules"), withIntermediateDirectories: true)
        let matches = await WorkspaceFiles.preview(
            [".env*", "node_modules/", "README.md", "CLAUDE.local.md", "!.env.local", "*.log"],
            in: project
        )
        #expect(matches[".env*"] == .files(2))
        #expect(matches["node_modules/"] == .folder)
        #expect(matches["README.md"] == .file)
        #expect(matches["CLAUDE.local.md"] == .notFound)
        #expect(matches["!.env.local"] == .unknown)
        #expect(matches["*.log"] == .notFound)
    }
}

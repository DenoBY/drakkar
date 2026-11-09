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

import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Workspace settings files")
struct WorkspaceFilesTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Kept local adds one .drakkar/ line to info/exclude and Committed takes it out, other lines stay")
    func exclude() async throws {
        let exclude = try folder().appending(path: "info/exclude")
        #expect(await !WorkspaceFiles.isExcluded(excludeFile: exclude))
        try await WorkspaceFiles.setExcluded(true, excludeFile: exclude)
        try await WorkspaceFiles.setExcluded(true, excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "/.drakkar/\n")
        try Data("# mine\n/.worktrees/\n.drakkar\n".utf8).write(to: exclude)
        #expect(await WorkspaceFiles.isExcluded(excludeFile: exclude))
        try await WorkspaceFiles.setExcluded(false, excludeFile: exclude)
        #expect(try String(contentsOf: exclude, encoding: .utf8) == "# mine\n/.worktrees/\n")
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

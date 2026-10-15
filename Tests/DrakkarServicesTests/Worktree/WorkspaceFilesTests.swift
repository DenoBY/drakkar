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
        let linkPath = link.path(percentEncoded: false)
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: linkPath) == target.path(percentEncoded: false)
        )
        #expect(try String(contentsOf: target, encoding: .utf8) == "# mine\n/.drakkar/\n")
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

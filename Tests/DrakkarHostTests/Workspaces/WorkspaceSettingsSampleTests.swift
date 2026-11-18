import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// The host writes `workspace.json` byte for byte as the app wrote it from the same file.
@Suite("Workspace settings samples")
struct WorkspaceSettingsSampleTests {
    let disk = WorkspaceSettingsDisk(log: DrakkarLog.silent)

    private func project(holding config: String?) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-samples-\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = root.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let config { try Data(config.utf8).write(to: file) }
        return root
    }

    @Test(
        "A save of each file the app wrote writes what the app wrote, every key of the user's kept",
        arguments: [
            ("current", WorkspaceSettingsSamples.current),
            ("withoutSync", WorkspaceSettingsSamples.withoutSync),
            ("oldNames", WorkspaceSettingsSamples.oldNames),
            ("badValues", WorkspaceSettingsSamples.badValues),
            ("empty", WorkspaceSettingsSamples.empty),
        ]
    )
    func saved(name: String, sample: String) async throws {
        let root = try project(holding: sample)
        defer { try? FileManager.default.removeItem(at: root) }
        let edit = WorkspaceConfigEdit(
            setup: .set("make up && echo 'привет' > /tmp/x"),
            teardown: .clear,
            copy: .set([".env", "vendor/"]),
            sync: .set([]),
            removedPresets: .clear
        )
        let written = try await disk.write(.replace(edit, expecting: Data(sample.utf8)), in: root)
        let expected = try #require(WorkspaceSettingsSamples.saved[name])
        #expect(written.flatMap { String(bytes: $0, encoding: .utf8) } == expected)
        let onDisk = try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath))
        #expect(String(bytes: onDisk, encoding: .utf8) == expected)
    }

    @Test(
        "A file that is no JSON object is read as none and never written over",
        arguments: [WorkspaceSettingsSamples.broken, WorkspaceSettingsSamples.array]
    )
    func notAnObject(sample: String) async throws {
        let root = try project(holding: sample)
        defer { try? FileManager.default.removeItem(at: root) }
        let edit = WorkspaceConfigEdit(setup: .set("make up"))
        await #expect(throws: WorkspaceFilesError.self) {
            try await disk.write(.replace(edit, expecting: Data(sample.utf8)), in: root)
        }
        let files = await disk.files(of: root, copyListFiles: [".worktreeinclude"])
        #expect(files.config == Data(sample.utf8))
        #expect(files.present == [WorkspaceConfig.relativePath])
        let read = ProjectWorkspaceSettings.read(
            files,
            preferences: ProjectPreferences(root: root),
            agents: AgentRegistry([])
        )
        #expect(read.commandSource == .preferences)
    }

    @Test("A new file is written as the app wrote it")
    func created() async throws {
        let full = try project(holding: nil)
        let some = try project(holding: nil)
        defer {
            try? FileManager.default.removeItem(at: full)
            try? FileManager.default.removeItem(at: some)
        }
        let config = WorkspaceConfig(
            setup: "make setup",
            teardown: "make down",
            fullSetup: "make full",
            copy: [".env", "a/b/"],
            sync: [],
            removedPresets: ["CLAUDE.md"]
        )
        let written = try await disk.write(.create(config), in: full)
        #expect(written.flatMap { String(bytes: $0, encoding: .utf8) } == WorkspaceSettingsSamples.createdFull)
        try await disk.write(.create(WorkspaceConfig(setup: "npm ci\n", copy: [])), in: some)
        let onDisk = try Data(contentsOf: some.appending(path: WorkspaceConfig.relativePath))
        #expect(String(bytes: onDisk, encoding: .utf8) == WorkspaceSettingsSamples.createdSome)
    }
}

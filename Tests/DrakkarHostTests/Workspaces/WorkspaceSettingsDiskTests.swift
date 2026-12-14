import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// `.drakkar/workspace/workspace.json` as the host writes it: only while it holds what the caller read, one write at
/// a time, every key it does not change kept.
@Suite("Workspace settings on the host's disk")
struct WorkspaceSettingsDiskTests {
    let disk = WorkspaceSettingsDisk(log: DrakkarLog.silent)

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Replaces the keys of `workspace.json` in `project` while it holds `expected`.
    private func replace(
        setup: WorkspaceConfigChange<String>,
        teardown: WorkspaceConfigChange<String>,
        fullSetup: WorkspaceConfigChange<String> = .unchanged,
        copy: WorkspaceConfigChange<[String]>,
        in project: URL,
        expecting expected: Data?
    ) async throws(WorkspaceFilesError) -> Data {
        let edit = WorkspaceConfigEdit(setup: setup, teardown: teardown, fullSetup: fullSetup, copy: copy)
        return try await disk.write(.replace(edit, expecting: expected), in: project) ?? Data()
    }

    @Test("A new workspace.json is written once and never overwritten")
    func createConfig() async throws {
        let project = try folder()
        let config = WorkspaceConfig(setup: "make up", teardown: nil, copy: [".env*"])
        try await disk.write(.create(config), in: project)
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let written = try WorkspaceConfig.decode(Data(contentsOf: file))
        #expect(written == config)
        await #expect(throws: WorkspaceFilesError.configExists) {
            try await disk.write(.create(WorkspaceConfig(setup: "other")), in: project)
        }
    }

    @Test("The full setup is written under fullSetup, read back, changed and cleared on its own")
    func fullSetupInFile() async throws {
        let project = try folder()
        let config = WorkspaceConfig(setup: "make up", fullSetup: "bash .drakkar/workspace/db-from-main.sh")
        try await disk.write(.create(config), in: project)
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let created = try Data(contentsOf: file)
        let object = try #require(JSONSerialization.jsonObject(with: created) as? [String: Any])
        #expect((object["fullSetup"] as? String) == "bash .drakkar/workspace/db-from-main.sh")
        #expect(try WorkspaceConfig.decode(created) == config)

        let changed = try await replace(
            setup: .unchanged,
            teardown: .unchanged,
            fullSetup: .set("make full"),
            copy: .unchanged,
            in: project,
            expecting: created
        )
        #expect(try WorkspaceConfig.decode(changed) == WorkspaceConfig(setup: "make up", fullSetup: "make full"))
        let kept = try await replace(
            setup: .set("npm ci"),
            teardown: .unchanged,
            copy: .unchanged,
            in: project,
            expecting: changed
        )
        #expect(try WorkspaceConfig.decode(kept).fullSetup == "make full")
        let cleared = try await replace(
            setup: .unchanged,
            teardown: .unchanged,
            fullSetup: .clear,
            copy: .unchanged,
            in: project,
            expecting: kept
        )
        #expect(try WorkspaceConfig.decode(cleared) == WorkspaceConfig(setup: "npm ci"))
        let files = await disk.files(of: project, copyListFiles: [])
        let settings = ProjectWorkspaceSettings.read(
            files,
            preferences: ProjectPreferences(root: project),
            agents: AgentRegistry([])
        )
        #expect(settings.fullSetup == nil)
    }

    @Test("Replacing workspace.json changes only setup, teardown and copy, other keys stay")
    func replaceConfig() async throws {
        let project = try folder()
        let file = project.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data(#"{"setup": "make up", "teardown": "make down", "ports": {"web": 3000}}"#.utf8)
        try original.write(to: file)

        let written = try await replace(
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

        let again = try await replace(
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
        let written = try await replace(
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
            try await replace(
                setup: .set("npm ci"),
                teardown: .unchanged,
                copy: .unchanged,
                in: project,
                expecting: read
            )
        }
        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await replace(
                setup: .set("npm ci"),
                teardown: .unchanged,
                copy: .unchanged,
                in: project,
                expecting: nil
            )
        }
        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await disk.write(.remove(expecting: read), in: project)
        }
        await #expect(throws: WorkspaceFilesError.changedMeanwhile) {
            try await disk.write(.restore(nil, expecting: read), in: project)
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
                    do throws(WorkspaceFilesError) {
                        return .success(
                            try await replace(
                                setup: .set(setup),
                                teardown: .unchanged,
                                copy: .unchanged,
                                in: project,
                                expecting: read
                            )
                        )
                    } catch {
                        return .failure(error)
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

        try await disk.write(.remove(expecting: bytes), in: project)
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
        try await disk.write(.remove(expecting: original), in: project)

        try await disk.write(.restore(original, expecting: nil), in: project)
        #expect(try Data(contentsOf: file) == original)

        let other = try folder()
        let created = try await replace(
            setup: .set("npm ci"),
            teardown: .unchanged,
            copy: .unchanged,
            in: other,
            expecting: nil
        )
        try await disk.write(.restore(nil, expecting: created), in: other)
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
            try await replace(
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
            try await replace(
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

    @Test("A workspace.json linked inside the project is written at its target, in its mode; removing takes the link")
    func linkedConfig() async throws {
        let project = try folder()
        let shared = project.appending(path: "shared", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let target = shared.appending(path: "workspace.json")
        let bytes = Data(#"{"setup": "make up"}"#.utf8)
        try bytes.write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: target.path)
        let link = project.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = "../../shared/workspace.json"
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: destination)

        let written = try await replace(
            setup: .set("npm ci"),
            teardown: .unchanged,
            copy: .unchanged,
            in: project,
            expecting: bytes
        )
        #expect(try Data(contentsOf: target) == written)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == destination)
        let permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions]
        #expect((permissions as? NSNumber)?.intValue == 0o640)

        try await disk.write(.remove(expecting: written), in: project)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    @Test("A link that leads workspace.json out of the project is never written through; removing takes the link")
    func linkOutOfProject() async throws {
        let project = try folder()
        let elsewhere = try folder()
        let outside = elsewhere.appending(path: "workspace.json")
        let bytes = Data(#"{"setup": "make up"}"#.utf8)
        try bytes.write(to: outside)
        let link = project.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let refused = WorkspaceFilesError.writeFailed(
            path: link.path(percentEncoded: false),
            reason: "it leads out of the project"
        )

        await #expect(throws: refused) {
            try await replace(setup: .set("x"), teardown: .unchanged, copy: .unchanged, in: project, expecting: bytes)
        }
        await #expect(throws: refused) {
            try await disk.write(.restore(Data("{}".utf8), expecting: bytes), in: project)
        }
        #expect(try Data(contentsOf: outside) == bytes)
        // A missing file at a link's end is not made there either.
        try FileManager.default.removeItem(at: outside)
        await #expect(throws: refused) {
            try await replace(setup: .set("x"), teardown: .unchanged, copy: .unchanged, in: project, expecting: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: outside.path))
        try bytes.write(to: outside)

        try await disk.write(.remove(expecting: bytes), in: project)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(try Data(contentsOf: outside) == bytes)

        // A linked .drakkar/ leads the new file out as well.
        let drakkar = project.appending(path: ".drakkar")
        try FileManager.default.removeItem(at: drakkar)
        try FileManager.default.createSymbolicLink(at: drakkar, withDestinationURL: elsewhere)
        await #expect(throws: refused) {
            try await disk.write(.create(WorkspaceConfig(setup: "make up")), in: project)
        }
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appending(path: "workspace").path))
    }
}

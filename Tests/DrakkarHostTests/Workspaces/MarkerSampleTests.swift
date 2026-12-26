import DrakkarModel
import Foundation
import Testing

@testable import DrakkarHost

/// The host reads the `drakkar.json` of version 1 and writes this version's, and `drakkar-folder.json`, byte for byte.
@Suite("Marker samples")
struct MarkerSampleTests {
    /// Each change of a marker the host makes, as the samples name it.
    static let changes: [(String, [MarkerChange])] = [
        (
            "branch",
            [.branch(from: "ws-1", to: "feature/renamed"), .branch(from: "feature/login", to: "feature/renamed")]
        ),
        ("standIn", [.standIn(AgentSeat(pane: "pane-new", session: "sess-new"))]),
        ("group", [.group(nil)]),
        ("cameBack", [.cameBackFromTrash]),
    ]

    private func file(holding text: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-markers-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: DrakkarWorktreeMarker.fileName)
        try Data(text.utf8).write(to: file)
        return file
    }

    @Test("Each change of each marker of version 1, the hook's and plutil's too, loses nothing and writes this version")
    func changed() async throws {
        let markers = WorktreeMarkers(log: DrakkarLog.silent)
        for (name, original) in MarkerSamples.originals {
            for (change, steps) in Self.changes {
                let file = try file(holding: original)
                defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                for step in steps {
                    try await markers.update(at: file) { step.apply(to: &$0) }
                }
                let expected = try #require(MarkerSamples.changed["\(name).\(change)"])
                #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == expected, "\(name).\(change)")
            }
        }
    }

    @Test("A block of ports given to each marker the app wrote writes what the app wrote")
    func portsGiven() async throws {
        let markers = WorktreeMarkers(log: DrakkarLog.silent)
        for (name, original) in MarkerSamples.originals {
            let file = try file(holding: original)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            try await markers.update(at: file) { $0.ports = PortBlock(base: 41100, count: 10) }
            let expected = try #require(MarkerSamples.changed["\(name).ports"])
            #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == expected, "\(name)")
        }
    }

    @Test("A marker a newer Drakkar wrote is left as it is, by every change")
    func newerMarkerStays() async throws {
        let markers = WorktreeMarkers(log: DrakkarLog.silent)
        let newer = """
            {
              "base" : "main",
              "branch" : "feature/login",
              "id" : "8C9E0D4A-1B2C-4D5E-8F90-123456789ABC",
              "name" : "ws-1",
              "projectRoot" : "/Users/me/shop",
              "later" : { "kept" : true },
              "version" : \(DrakkarWorktreeMarker.currentVersion + 1)
            }
            """
        for (change, steps) in Self.changes {
            let file = try file(holding: newer)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            for step in steps {
                #expect(try await markers.update(at: file) { step.apply(to: &$0) } == nil, "\(change)")
            }
            #expect(try await markers.update(at: file) { $0.ports = PortBlock(base: 41100, count: 10) } == nil)
            #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == newer, "\(change)")
        }
    }

    @Test("A new marker is written as the app wrote it")
    func written() async throws {
        var marker = DrakkarWorktreeMarker(
            id: try #require(UUID(uuidString: "6E7F8091-A2B3-44C5-D6E7-F8091A2B3C4D")),
            projectRoot: "/Users/me/src/folder/web",
            name: "ws-4",
            branch: "feature/new",
            base: "main",
            parent: "/Users/me/.drakkar/worktrees/folder-1/ws-1/web",
            parentID: UUID(uuidString: "7F8091A2-B3C4-45D6-E7F8-091A2B3C4D5E"),
            parentBranch: "ws-1",
            groupID: UUID(uuidString: "6B8D7E2A-1C3F-4E5A-9B7C-2D1E0F3A4B5C"),
            task: "Do it",
            createdBy: .agent,
            sessionID: "sess-4",
            paneID: "pane-4",
            ports: PortBlock(base: 41030, count: 10),
            groupPorts: PortBlock(base: 41020, count: 30)
        )
        marker.cameBackFromTrash = false
        let file = try file(holding: "")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try await WorktreeMarkers(log: DrakkarLog.silent).write(marker, to: file)
        #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == MarkerSamples.written)
    }

    @Test("The marker v0.12.0 wrote reads with who asked and who stands in, and is written back the same")
    func releasedMarker() async throws {
        let sample = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/DataFiles/v0.12.0/\(DrakkarWorktreeMarker.fileName)")
        let marker = try #require(WorktreeMarkers.read(at: sample, log: .silent))
        let standIn = AgentSeat(pane: "pane-2", session: "sess-2")
        #expect(marker.requester == AgentRequester(pane: "pane-1", session: "sess-1", standIn: standIn))
        let file = try file(holding: "")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try await WorktreeMarkers(log: DrakkarLog.silent).write(marker, to: file)
        #expect(try Data(contentsOf: file) == Data(contentsOf: sample))
    }

    @Test("A file that is no marker is left as it is")
    func notAMarker() async throws {
        let file = try file(holding: #"{"name": "ws-1"}"#)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(try await WorktreeMarkers(log: DrakkarLog.silent).update(at: file) { $0.branch = "x" } == nil)
        #expect(String(bytes: try Data(contentsOf: file), encoding: .utf8) == #"{"name": "ws-1"}"#)
    }

    @Test("The note of a copied .drakkar/workspace the app wrote reads, and the host's reads as the app reads it")
    func copiedFolderNote() async throws {
        let contents = [".drakkar/workspace/setup.sh": "ab08", ".drakkar/workspace/workspace.json": "cd19"]
        // The app wrote it with a plain encoder: no order of keys, escaped slashes.
        let appWrote = #"{".drakkar\/workspace\/workspace.json":"cd19",".drakkar\/workspace\/setup.sh":"ab08"}"#
        let file = try file(holding: appWrote)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        #expect(WorktreeMarkers.copiedFolder(at: file, log: DrakkarLog.silent) == contents)
        try await WorktreeMarkers(log: DrakkarLog.silent).noteCopiedFolder(contents, at: file)
        #expect(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file)) == contents)
        try Data("not json".utf8).write(to: file)
        #expect(WorktreeMarkers.copiedFolder(at: file, log: DrakkarLog.silent) == nil)
    }
}

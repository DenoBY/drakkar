import DrakkarModel
import Foundation
import Testing

@Suite("Shared files: which machine's version goes where, by the baselines")
struct SharedFilesSyncTests {
    private static let x = SharedFilesVersion(files: ["docs/a.md": "x"])
    private static let y = SharedFilesVersion(files: ["docs/a.md": "y"])
    private static let z = SharedFilesVersion(files: ["docs/a.md": "z"])
    private static let none = SharedFilesVersion()

    private static func base(_ version: SharedFilesVersion, at: Int64 = 1_000) -> SharedFilesBaseline {
        SharedFilesBaseline(version: version, at: at)
    }

    @Test("A change on either machine goes to the other, whichever it is")
    func oneSideChanged() {
        let baselines = ["mac": Self.base(Self.x), "box": Self.base(Self.x)]
        #expect(
            SharedFilesSync.step(current: ["mac": Self.y, "box": Self.x], baselines: baselines, order: ["mac", "box"])
                == .send(source: "mac", targets: ["box"])
        )
        #expect(
            SharedFilesSync.step(current: ["mac": Self.x, "box": Self.y], baselines: baselines, order: ["mac", "box"])
                == .send(source: "box", targets: ["mac"])
        )
    }

    @Test("The same everywhere: nothing goes; the same change made on both is no conflict")
    func inStep() {
        let baselines = ["mac": Self.base(Self.x), "box": Self.base(Self.x)]
        #expect(SharedFilesSync.step(current: ["mac": Self.x, "box": Self.x], baselines: baselines) == .inStep(Self.x))
        #expect(SharedFilesSync.step(current: ["mac": Self.y, "box": Self.y], baselines: baselines) == .inStep(Self.y))
    }

    @Test("Changed on both machines each its own way: the user chooses, and the version chosen goes")
    func conflict() {
        let baselines = ["mac": Self.base(Self.x), "box": Self.base(Self.x)]
        let current = ["mac": Self.y, "box": Self.z]
        #expect(
            SharedFilesSync.step(current: current, baselines: baselines, order: ["mac", "box"])
                == .conflict(["mac", "box"])
        )
        #expect(
            SharedFilesSync.step(current: current, baselines: baselines, chosen: "box", order: ["mac", "box"])
                == .send(source: "box", targets: ["mac"])
        )
    }

    @Test("A file deleted on one machine goes from the others: what they hold that it lacks goes to the Trash there")
    func deletion() {
        let baselines = ["mac": Self.base(Self.x), "box": Self.base(Self.x)]
        #expect(
            SharedFilesSync.step(
                current: ["mac": Self.none, "box": Self.x],
                baselines: baselines,
                order: ["mac", "box"]
            )
                == .send(source: "mac", targets: ["box"])
        )
        #expect(SharedFilesSync.leftOver(on: Self.x, by: Self.none) == ["docs/a.md"])
        let two = SharedFilesVersion(files: ["docs/a.md": "x", "docs/b.md": "b"])
        #expect(SharedFilesSync.leftOver(on: two, by: Self.x) == ["docs/b.md"])
    }

    @Test("A machine that was off and changed nothing catches up with what the others agreed on meanwhile")
    func catchUpAfterOffline() {
        // dev-1 was off while the line went from x to y on this Mac and HardBox.
        let baselines = [
            "mac": Self.base(Self.y, at: 2_000), "box": Self.base(Self.y, at: 2_000), "dev": Self.base(Self.x),
        ]
        #expect(
            SharedFilesSync.step(
                current: ["mac": Self.y, "box": Self.y, "dev": Self.x],
                baselines: baselines,
                order: ["mac", "box", "dev"]
            ) == .send(source: "mac", targets: ["dev"])
        )
    }

    @Test("A machine that changed the line while off from what the others replaced meanwhile meets their change")
    func changedWhileOffline() {
        // dev-1 changed x to z while off; this Mac and HardBox went from x to y meanwhile.
        let baselines = [
            "mac": Self.base(Self.y, at: 2_000), "box": Self.base(Self.y, at: 2_000), "dev": Self.base(Self.x),
        ]
        #expect(
            SharedFilesSync.step(
                current: ["mac": Self.y, "box": Self.y, "dev": Self.z],
                baselines: baselines,
                order: ["mac", "box", "dev"]
            ) == .conflict(["mac", "box", "dev"])
        )
    }

    @Test("A line just shared: a machine without it takes it; two different versions ask the user")
    func justShared() {
        #expect(
            SharedFilesSync.step(current: ["mac": Self.x, "box": Self.none], baselines: [:], order: ["mac", "box"])
                == .send(source: "mac", targets: ["box"])
        )
        #expect(
            SharedFilesSync.step(current: ["mac": Self.x, "box": Self.y], baselines: [:], order: ["mac", "box"])
                == .conflict(["mac", "box"])
        )
    }

    @Test("The version of the files a send takes: each file's hash, +x after one that runs")
    func version() {
        let version = SharedFilesVersion([
            SentFile(path: "bin/run", size: 1, sha256: "aa", isExecutable: true),
            SentFile(path: "notes.md", size: 1, sha256: "bb", isExecutable: false),
        ])
        #expect(version.files == ["bin/run": "aa+x", "notes.md": "bb"])
    }
}

@Suite("Shared files: the list every machine shares beside each machine's own")
struct SharedCopyListTests {
    private static let presets = [
        SyncPreset(path: ".claude", agents: ["claude"], readers: ["Claude Code"], isFolder: true)
    ]

    @Test("A machine's list is the shared lines, then its own without them")
    func joined() {
        let shared = SharedCopyList(rows: [CopyRow(path: "docs/", mode: .sync), CopyRow(path: ".env", mode: .copy)])
        #expect(shared.sync == ["docs"] && shared.copy == [".env"])
        let own = WorkspaceCopyList(copied: [".env", "vendor/"], synced: ["docs", "notes"], presets: Self.presets)
        let list = shared.joined(with: own)
        #expect(list.copied == [".env", "vendor/"])
        #expect(list.synced == ["docs", "notes"])
        #expect(own.without(shared).copied == ["vendor/"] && own.without(shared).synced == ["notes"])
    }

    @Test("A line named twice is one; a synced one is normalized")
    func rows() {
        let list = SharedCopyList(rows: [
            CopyRow(path: "/docs/", mode: .sync), CopyRow(path: "docs", mode: .sync),
            CopyRow(path: "docs", mode: .copy),
        ])
        #expect(list.sync == ["docs"] && list.copy.isEmpty)
        #expect(list.contains("/docs/") && !list.contains("vendor/"))
    }

    @Test("A list this Drakkar cannot read in part keeps what it can")
    func decodes() throws {
        let json = #"{"copy": [".env"], "sync": 3, "drakkarFolder": true}"#
        let list = try JSONDecoder().decode(SharedCopyList.self, from: Data(json.utf8))
        #expect(list == SharedCopyList(copy: [".env"], drakkarFolder: true))
    }
}

import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// The settings a project's files make, read through its host: the same as the app made of the same files before.
@Suite("Workspace settings read from samples")
struct WorkspaceSettingsReadSampleTests {
    /// What the app made of a sample: the commands, the copy list and where they came from.
    struct Read: Equatable, CustomStringConvertible {
        var setup: String?
        var teardown: String?
        var fullSetup: String?
        var copy: [String]
        var sync: [String]
        var removed: [String] = []
        var fromRepository = true
        var listFile: String?
        /// The commands of `workspace.json` for an approval, `nil` for Drakkar's own.
        var repository: WorkspaceCommands?

        var description: String {
            "\(String(describing: setup)) \(String(describing: teardown)) \(copy) \(sync) \(removed) \(fromRepository)"
        }
    }

    /// The copy list of `.worktreeinclude`, as the app read it.
    static let include = "# comment\n.env\n\n  !.env.example  \r\nnode_modules/\r.drakkar/workspace\n"
    static let includeCopy = [".env", "!.env.example", "node_modules/"]
    /// The fingerprint of the script `echo hi\n`.
    static let script = [
        ".drakkar/workspace/setup.sh": "ab08508fdf5ca4da5c4995987bc41c56c048aaa5eeb046417ae4049b7d40286e"
    ]

    /// What the app read of each sample, without and with `.worktreeinclude`, the project's own lists being
    /// `[".prefs"]` copied and `["p"]` synced.
    static func expected(_ name: String, include: Bool, scripts: [String: String]) -> Read {
        let commands = { (setup: String?, teardown: String?, fullSetup: String?) in
            WorkspaceCommands(setup: setup, teardown: teardown, fullSetup: fullSetup, files: scripts)
        }
        let fromPreferences = Read(copy: [".prefs"], sync: ["p"], fromRepository: false)
        let fromInclude = Read(copy: includeCopy, sync: [], listFile: ".worktreeinclude")
        switch name {
        case "current":
            return Read(
                setup: "make setup",
                teardown: "make down",
                fullSetup: "make full",
                copy: [".env", "node_modules/"],
                sync: ["CLAUDE.md", ".claude"],
                removed: ["CLAUDE.local.md"],
                repository: commands("make setup", "make down", "make full")
            )
        case "withoutSync":
            return Read(
                setup: "npm ci",
                copy: [".env", ".claude/settings.local.json", "node_modules/"],
                sync: ["CLAUDE.local.md"],
                repository: commands("npm ci", nil, nil)
            )
        case "oldNames":
            return Read(
                teardown: "make down",
                copy: [".env.local"],
                sync: ["docs/private"],
                repository: commands(nil, "make down", nil)
            )
        case "badValues":
            return Read(copy: [], sync: [".claude"], repository: commands(nil, nil, nil))
        case "empty":
            var read = include ? fromInclude : fromPreferences
            read.repository = commands(nil, nil, nil)
            return read
        default:
            return include ? fromInclude : fromPreferences
        }
    }

    static let samples: [(String, String)] = [
        (
            "current",
            #"{"copy":[".env","node_modules/"],"fullSetup":"make full","removedPresets":["CLAUDE.local.md"],"setup":"make setup","sync":["CLAUDE.md",".claude"],"teardown":"make down"}"#
        ),
        (
            "withoutSync",
            #"{"setup":"npm ci","copy":[".env","CLAUDE.local.md",".claude/settings.local.json","node_modules/"]}"#
        ),
        (
            "oldNames",
            #"{"copied":[".env"],"synced":[".claude"],"copy":[".env.local",".drakkar/workspace/"],"sync":["docs/private/",".drakkar"],"extra":{"nested":[1,2.5,true,null,"a/b"],"empty":[],"none":{}},"teardown":"make down","note":"привет \u001f \"q\" \\ / é"}"#
        ),
        ("badValues", #"{"setup": 3, "copy": "x", "sync": [".claude"], "teardown": null}"#),
        ("broken", "not json"),
        ("empty", "{}"),
        ("array", "[1,2]"),
    ]

    @Test(
        "Each sample, with and without .worktreeinclude and a script, reads as the app read it",
        arguments: [false, true]
    )
    func readsAsTheAppDid(withScript: Bool) throws {
        for (name, text) in Self.samples {
            for include in [false, true] {
                let folder = try TempFolder()
                let root = folder.url
                let file = root.appending(path: WorkspaceConfig.relativePath)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(text.utf8).write(to: file)
                if include { try Data(Self.include.utf8).write(to: root.appending(path: ".worktreeinclude")) }
                if withScript {
                    try Data("echo hi\n".utf8).write(to: root.appending(path: ".drakkar/workspace/setup.sh"))
                }
                let preferences = ProjectPreferences(root: root, copyPaths: [".prefs"], syncPaths: ["p"])
                let settings = ProjectWorkspaceSettings.onDisk(project: root, preferences: preferences)
                var read = Read(
                    setup: settings.setup,
                    teardown: settings.teardown,
                    fullSetup: settings.fullSetup,
                    copy: settings.copy,
                    sync: settings.sync,
                    removed: settings.removedPresets,
                    fromRepository: settings.copyFromRepository,
                    listFile: settings.copyListFile
                )
                if case .repository(let commands) = settings.commandSource { read.repository = commands }
                #expect(
                    read == Self.expected(name, include: include, scripts: withScript ? Self.script : [:]),
                    "\(name), include \(include)"
                )
                #expect(
                    ProjectWorkspaceSettings.isSetUpOnDisk(project: root, preferences: ProjectPreferences(root: root))
                )
            }
        }
    }

    @Test("A project with only .worktreeinclude copies its lines, and with nothing is not set up")
    func includeOnly() throws {
        let folder = try TempFolder()
        #expect(
            !ProjectWorkspaceSettings.isSetUpOnDisk(
                project: folder.url,
                preferences: ProjectPreferences(root: folder.url)
            )
        )
        try Data(Self.include.utf8).write(to: folder.url.appending(path: ".worktreeinclude"))
        let settings = ProjectWorkspaceSettings.onDisk(
            project: folder.url,
            preferences: ProjectPreferences(root: folder.url)
        )
        #expect(settings.copy == Self.includeCopy && settings.sync.isEmpty && settings.removedPresets.isEmpty)
        #expect(settings.copyFromRepository && settings.copyListFile == ".worktreeinclude")
        #expect(settings.commandSource == .preferences)
        #expect(
            ProjectWorkspaceSettings.isSetUpOnDisk(
                project: folder.url,
                preferences: ProjectPreferences(root: folder.url)
            )
        )
    }
}

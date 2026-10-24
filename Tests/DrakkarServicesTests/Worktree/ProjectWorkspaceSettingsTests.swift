import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

/// The copy list with its modes, as a project's workspace settings read it from each place it is kept.
@Suite("Workspace settings: copied and synced lines")
struct ProjectWorkspaceSettingsTests {
    @Test("Settings kept before modes sync every preset, CLAUDE.local.md of the list included, unasked")
    func legacyPreferences() throws {
        let folder = try TempFolder()
        let old = ProjectPreferences(root: folder.url, copyPaths: [".env", "CLAUDE.local.md", "vendor/"])
        let settings = ProjectWorkspaceSettings.read(project: folder.url, preferences: old)
        #expect(settings.copy == [".env", "vendor/"])
        #expect(settings.sync == ["CLAUDE.local.md"])
        #expect(settings.syncedRoots == ["CLAUDE.local.md", "CLAUDE.md", ".claude"])

        let fresh = ProjectPreferences(root: folder.url)
        let never = ProjectWorkspaceSettings.read(project: folder.url, preferences: fresh)
        #expect(never.copy == WorkspaceConfig.defaultCopy)
        #expect(never.syncedRoots == ["CLAUDE.md", ".claude", "CLAUDE.local.md"])
    }

    @Test("Synced lines and removed presets on this Mac decide the roots; a removed preset is not synced")
    func preferencesWithModes() throws {
        let folder = try TempFolder()
        let entry = ProjectPreferences(
            root: folder.url,
            copyPaths: [".env", ".claude/"],
            syncPaths: ["notes"],
            removedPresets: ["CLAUDE.md"]
        )
        let settings = ProjectWorkspaceSettings.read(project: folder.url, preferences: entry)
        #expect(settings.copy == [".env", ".claude/"])
        #expect(settings.sync == ["notes"])
        #expect(settings.removedPresets == ["CLAUDE.md"])
        #expect(settings.syncedRoots == ["notes", "CLAUDE.local.md"])
        #expect(ProjectWorkspaceSettings.isSetUp(project: folder.url, preferences: entry))
        let removedOnly = ProjectPreferences(root: folder.url, removedPresets: [".claude"])
        #expect(ProjectWorkspaceSettings.isSetUp(project: folder.url, preferences: removedOnly))
    }

    @Test("The project file's sync and removedPresets win over this Mac's; without sync it reads as before modes")
    func projectFile() throws {
        let folder = try TempFolder()
        let entry = ProjectPreferences(root: folder.url, copyPaths: ["mine"], syncPaths: ["mine-too"])
        try folder.write(
            #"{"copy": [".env"], "sync": ["docs/private"], "removedPresets": ["CLAUDE.local.md"]}"#,
            to: WorkspaceConfig.relativePath
        )
        let settings = ProjectWorkspaceSettings.read(project: folder.url, preferences: entry)
        #expect(settings.copyFromRepository)
        #expect(settings.copy == [".env"] && settings.sync == ["docs/private"])
        #expect(settings.syncedRoots == ["docs/private", "CLAUDE.md", ".claude"])

        try folder.write(#"{"copy": [".env", "CLAUDE.md"]}"#, to: WorkspaceConfig.relativePath)
        let legacy = ProjectWorkspaceSettings.read(project: folder.url, preferences: entry)
        #expect(legacy.copy == [".env"] && legacy.sync == ["CLAUDE.md"])
    }

    @Test(".worktreeinclude lines are copied; a preset in it is synced, as before modes")
    func worktreeInclude() throws {
        let folder = try TempFolder()
        try folder.write("vendor/\n.claude/\n", to: WorkspaceConfig.worktreeIncludePath)
        let entry = ProjectPreferences(root: folder.url, syncPaths: ["notes"], removedPresets: ["CLAUDE.md"])
        let settings = ProjectWorkspaceSettings.read(project: folder.url, preferences: entry)
        #expect(settings.copyFromRepository)
        #expect(settings.copy == ["vendor/", ".claude/settings.local.json"])
        #expect(settings.sync == [".claude"])
        #expect(settings.syncedRoots == [".claude", "CLAUDE.md", "CLAUDE.local.md"])
    }

    @Test("Synced lines and removed presets survive a save and load; an entry without them reads as before modes")
    func preferencesCoding() throws {
        let root = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
        let entry = ProjectPreferences(root: root, syncPaths: [], removedPresets: ["CLAUDE.md"])
        #expect(!entry.isEmpty)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded.syncPaths == [] && decoded.removedPresets == ["CLAUDE.md"])

        let old = #"{"root": "file:///Users/dev/Projects/sundial/", "copyPaths": [".env"]}"#
        let migrated = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(migrated.syncPaths == nil && migrated.removedPresets.isEmpty)
    }
}

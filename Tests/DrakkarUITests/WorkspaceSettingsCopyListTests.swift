import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: the copy list's copied and synced lines")
struct WorkspaceSettingsCopyListTests {
    /// `CLAUDE.md` and `.claude/` on disk and ignored, `CLAUDE.local.md` absent.
    private static let presets = CopyListFacts(
        syncable: ["Vendor/", "docs"],
        presets: [
            PresetFacts(
                preset: SyncPreset(path: "CLAUDE.md", agent: "claude", reader: "Claude Code", isFolder: false),
                exists: true,
                isIgnored: true
            ),
            PresetFacts(
                preset: SyncPreset(path: ".claude", agent: "claude", reader: "Claude Code", isFolder: true),
                exists: true,
                isIgnored: true
            ),
            PresetFacts(
                preset: SyncPreset(path: "CLAUDE.local.md", agent: "claude", reader: "Claude Code", isFolder: false),
                exists: false,
                isIgnored: false
            ),
        ]
    )
    private static let matches: [String: CopyMatch] = [
        "CLAUDE.md": .file, ".claude": .folder, "CLAUDE.local.md": .notFound, "Vendor/": .folder, "docs": .folder,
        "notes/": .folder, ".env*": .files(2), ".claude/settings.local.json": .notFound, "one*": .files(1),
        "gone/": .notFound,
    ]

    private static let disk = CopyListDisk(facts: presets, matches: matches)

    private static func rows(
        _ lines: [CopyRow],
        removed: [String] = [],
        facts: CopyListFacts = presets,
        carries: Bool = false,
        order: [String]? = nil
    ) -> [WorkspaceCopyRow] {
        WorkspaceSettingsForm.copyRows(
            lines: lines,
            removedPresets: removed,
            disk: CopyListDisk(facts: facts, matches: matches),
            carriesDrakkarFolder: carries,
            order: order
        )
    }

    private static func draft(copy: [String], sync: [String] = [], removed: [String] = []) -> WorkspaceSettingsDraft {
        WorkspaceSettingsDraft(
            WorkspaceSettingsSnapshot(
                source: .drakkar,
                setup: nil,
                teardown: nil,
                copy: copy,
                sync: sync,
                removedPresets: removed,
                copyFromRepository: false,
                repositoryCommands: nil,
                isApproved: true,
                isSkipped: false
            )
        )
    }

    private static func copied(_ path: String) -> CopyRow { CopyRow(path: path, mode: .copied) }
    private static func synced(_ path: String) -> CopyRow { CopyRow(path: path, mode: .synced) }

    @Test("The presets the project keeps out of git are synced lines tagged claude; a copied folder says folder")
    func defaultPresets() {
        let rows = Self.rows([Self.copied("Vendor/")])
        #expect(rows.map(\.title) == ["CLAUDE.md", ".claude/", "Vendor/"])
        #expect(rows.map(\.mode) == [.synced, .synced, .copied])
        #expect(rows.map { $0.preset?.agent } == ["claude", "claude", nil])
        #expect(rows.map(\.meta) == ["", "", "folder"])
        #expect(rows.map(\.canSync) == [true, true, true])
    }

    @Test("Synced lines, .drakkar/, then the default rules that find something and the lines added")
    func order() {
        let rows = Self.rows(
            [
                Self.copied(".env*"), Self.copied(".claude/settings.local.json"), Self.copied("Vendor/"),
                Self.synced("docs"),
            ],
            carries: true
        )
        #expect(rows.map(\.title) == ["CLAUDE.md", ".claude/", "docs/", ".drakkar/", ".env*", "Vendor/"])
        #expect(rows.map(\.kind) == [.line, .line, .line, .scripts, .line, .line])
        #expect(rows[4].meta == "2 files")
    }

    @Test("A line keeps its place when its mode changes; lines added go last")
    func keepsPlace() {
        let loaded = Self.rows([Self.copied("Vendor/"), Self.synced("docs")])
        let order = loaded.map(\.orderKey)
        #expect(loaded.map(\.title) == ["CLAUDE.md", ".claude/", "docs/", "Vendor/"])
        let edited = Self.rows(
            [Self.synced("Vendor"), Self.copied("docs/"), Self.copied(".claude"), Self.copied("notes/")],
            order: order
        )
        #expect(edited.map(\.title) == ["CLAUDE.md", ".claude/", "docs/", "Vendor/", "notes/"])
        #expect(edited.map(\.mode) == [.synced, .copied, .copied, .synced, .copied])
        // Reopened, the list is in the usual order again.
        let reopened = Self.rows([Self.synced("Vendor"), Self.copied("docs/"), Self.copied(".claude")])
        #expect(reopened.map(\.title) == ["CLAUDE.md", "Vendor/", "docs/", ".claude/"])
    }

    @Test("Synced only for one path git ignores; the greyed-out segment says how to sync it")
    func canSync() throws {
        let rows = Self.rows([Self.copied("Vendor/"), Self.copied("notes/"), Self.copied("one*")])
        let notes = try #require(rows.first { $0.title == "notes/" })
        #expect(!notes.canSync)
        #expect(rows.first { $0.title == "one*" }?.canSync == false)
        #expect(rows.first { $0.title == "one*" }?.meta == "1 file")
        #expect(rows.first { $0.title == "Vendor/" }?.canSync == true)
        #expect(WorkspaceSettingsForm.cannotSyncHint("notes/") == "Add notes/ to .gitignore to sync it")
        // A preset git does not ignore cannot be synced either.
        var facts = Self.presets
        facts.presets[0].isIgnored = false
        let tracked = Self.rows([Self.copied("CLAUDE.md")], facts: facts)
        #expect(tracked.first { $0.title == "CLAUDE.md" }?.canSync == false)

        var draft = Self.draft(copy: ["notes/"])
        let row = Self.rows(draft.rows).first { $0.title == "notes/" }
        WorkspaceSettingsForm.setMode(.synced, of: try #require(row), in: &draft)
        #expect(draft.rows == [Self.copied("notes/")])
    }

    @Test("Switching a mode: a folder keeps its / when copied again; an implicit preset becomes a line")
    func switchMode() throws {
        var draft = Self.draft(copy: ["Vendor/"])
        var vendor = try #require(Self.rows(draft.rows).first { $0.title == "Vendor/" })
        WorkspaceSettingsForm.setMode(.synced, of: vendor, in: &draft)
        #expect(draft.rows == [Self.synced("Vendor")])
        vendor = try #require(Self.rows(draft.rows).first { $0.title == "Vendor/" })
        WorkspaceSettingsForm.setMode(.copied, of: vendor, in: &draft)
        #expect(draft.rows == [Self.copied("Vendor/")])

        let claude = try #require(Self.rows(draft.rows).first { $0.title == ".claude/" })
        WorkspaceSettingsForm.setMode(.copied, of: claude, in: &draft)
        #expect(draft.rows.last == Self.copied(".claude"))
        #expect(Self.rows(draft.rows).first { $0.title == ".claude/" }?.mode == .copied)
    }

    @Test("A removed preset is suggested; adding it makes a synced line at the end")
    func suggestions() throws {
        var draft = Self.draft(copy: ["Vendor/"], removed: ["CLAUDE.md", ".claude"])
        #expect(Self.rows(draft.rows, removed: draft.removedPresets).map(\.title) == ["Vendor/"])
        let suggested = WorkspaceSettingsForm.suggestions(disk: Self.disk, list: draft.list)
        #expect(suggested.map(\.title) == ["CLAUDE.md", ".claude/"])
        #expect(suggested.map { $0.preset?.agent } == ["claude", "claude"])
        // A preset the project lacks is not suggested.
        #expect(!suggested.contains { $0.title == "CLAUDE.local.md" })

        WorkspaceSettingsForm.addSuggestion(try #require(suggested.last), to: &draft)
        #expect(draft.removedPresets == ["CLAUDE.md"])
        let rows = Self.rows(draft.rows, removed: draft.removedPresets)
        #expect(rows.map(\.title) == [".claude/", "Vendor/"])
        #expect(rows.first?.mode == .synced)
        #expect(
            WorkspaceSettingsForm.suggestions(disk: Self.disk, list: draft.list)
                .map(\.title) == ["CLAUDE.md"]
        )
        // Nothing to suggest: Add file or folder opens the system's panel at once.
        #expect(
            WorkspaceSettingsForm.suggestions(disk: Self.disk, list: Self.draft(copy: []).list)
                .isEmpty
        )
    }

    @Test("Files picked in the project are copied lines; what the list shows already and .drakkar/ are not")
    func picked() {
        let root = URL(filePath: "/tmp/shop/", directoryHint: .isDirectory)
        var draft = Self.draft(copy: ["Vendor/"])
        let urls = [
            root.appending(path: "docs", directoryHint: .isDirectory),
            root.appending(path: ".env.local"),
            root.appending(path: "Vendor", directoryHint: .isDirectory),
            root.appending(path: ".claude", directoryHint: .isDirectory),
            root.appending(path: ".drakkar", directoryHint: .isDirectory),
            URL(filePath: "/tmp/elsewhere/a.txt"),
        ]
        WorkspaceSettingsForm.addPicked(urls, root: root, to: &draft)
        #expect(draft.rows == [Self.copied("Vendor/"), Self.copied("docs/"), Self.copied(".env.local")])
    }

    @Test("What a line says: tag, what it finds, the modes and × on hover")
    func texts() {
        #expect(WorkspaceSettingsForm.matchText(.files(2)) == "2 files")
        #expect(WorkspaceSettingsForm.matchText(.files(1)) == "1 file")
        #expect(WorkspaceSettingsForm.matchText(.folder) == "folder")
        #expect(WorkspaceSettingsForm.matchText(.notFound) == "not found")
        #expect(Self.rows([Self.copied("gone/")]).last?.meta == "not found")
        #expect(
            WorkspaceSettingsForm.modeHint(.copied) == "Copied when a workspace or agent copy is made; edits stay there"
        )
        #expect(
            WorkspaceSettingsForm.modeHint(.synced)
                == "A workspace brings edits back on Merge; agent copies share its files"
        )
        #expect(
            WorkspaceSettingsForm.tagHint(
                SyncPreset(path: "CLAUDE.md", agent: "claude", reader: "Claude Code", isFolder: false)
            ) == "Claude Code reads it"
        )
        let rows = Self.rows([Self.copied("Vendor/")])
        #expect(
            WorkspaceSettingsForm.removeHint(rows[1])
                == "Stop syncing .claude/: new workspaces won't get it unless it's in git"
        )
        #expect(WorkspaceSettingsForm.removeHint(rows[2]) == "Stop copying Vendor/")
        #expect(WorkspaceSettingsForm.suggestionHint == "Adds it as synced")
        #expect(WorkspaceSettingsForm.chooseFilesTitle == "Choose file or folder…")
    }

    @Test("The note under the list, on this Mac and from the repository")
    func note() {
        #expect(
            WorkspaceSettingsForm.copyNote(fromRepository: false)
                == "Copied once; synced brings edits back on Merge, and agent copies share their workspace's. "
                + "Folders are cloned on APFS: no extra space, a big one takes a few seconds. "
                + "Also reads .worktreeinclude if there is one."
        )
        #expect(
            WorkspaceSettingsForm.copyNote(fromRepository: true).hasSuffix(
                "a few seconds. The list comes from the repository: .drakkar/workspace.json or .worktreeinclude."
            )
        )
    }
}

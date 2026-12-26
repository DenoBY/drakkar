import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Workspace settings: the copy list's copied and synced lines")
struct WorkspaceSettingsCopyListTests {
    private static let agents = AgentDefinitions.known.registry
    /// `CLAUDE.md` and `.claude/` on disk and ignored, `CLAUDE.local.md` absent.
    private static let presets = CopyListFacts(
        syncable: ["Vendor/", "docs"],
        presets: [
            PresetFacts(
                preset: SyncPreset(path: "CLAUDE.md", agents: ["claude"], readers: ["Claude Code"], isFolder: false),
                exists: true,
                isIgnored: true
            ),
            PresetFacts(
                preset: SyncPreset(path: ".claude", agents: ["claude"], readers: ["Claude Code"], isFolder: true),
                exists: true,
                isIgnored: true
            ),
            PresetFacts(
                preset: SyncPreset(
                    path: "CLAUDE.local.md",
                    agents: ["claude"],
                    readers: ["Claude Code"],
                    isFolder: false
                ),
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

    private static let disk = CopyListDisk(
        facts: presets,
        matches: matches,
        presets: agents.presets,
        defaultCopy: agents.defaultCopy
    )

    private static func rows(
        _ lines: [CopyRow],
        removed: [String] = [],
        facts: CopyListFacts = presets,
        carries: Bool = false,
        shared: SharedCopyList = SharedCopyList(),
        order: [String]? = nil
    ) -> [WorkspaceCopyRow] {
        WorkspaceSettingsForm.copyRows(
            lines: lines,
            removedPresets: removed,
            shared: shared,
            disk: CopyListDisk(
                facts: facts,
                matches: matches,
                presets: agents.presets,
                defaultCopy: agents.defaultCopy
            ),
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

    private static func copied(_ path: String) -> CopyRow { CopyRow(path: path, mode: .copy) }
    private static func synced(_ path: String) -> CopyRow { CopyRow(path: path, mode: .sync) }

    @Test("The presets the project keeps out of git are synced lines tagged claude; a copied folder says folder")
    func defaultPresets() {
        let rows = Self.rows([Self.copied("Vendor/")])
        #expect(rows.map(\.title) == [".claude/", "Vendor/", "CLAUDE.md"])
        #expect(rows.map(\.mode) == [.sync, .copy, .sync])
        #expect(rows.map { $0.preset?.agents.first } == ["claude", nil, "claude"])
        #expect(rows.map(\.meta) == ["", "folder", ""])
        #expect(rows.map(\.canSync) == [true, true, true])
    }

    @Test(
        "Folders, .drakkar/workspace/ among them, then files, each by name; a default rule only if it finds something"
    )
    func order() {
        let rows = Self.rows(
            [
                Self.copied(".env*"), Self.copied(".claude/settings.local.json"), Self.copied("Vendor/"),
                Self.synced("docs"),
            ],
            carries: true
        )
        #expect(rows.map(\.title) == [".claude/", ".drakkar/workspace/", "docs/", "Vendor/", ".env*", "CLAUDE.md"])
        #expect(rows.map(\.kind) == [.line, .scripts, .line, .line, .line, .line])
        #expect(rows[4].meta == "2 files")
    }

    @Test("The lines every machine shares come first, then the machine's own; a line in both shows once, shared")
    func sharedFirst() {
        let shared = SharedCopyList(copy: [".env*"], sync: ["docs"], drakkarFolder: true)
        let rows = Self.rows([Self.copied(".env*"), Self.copied("Vendor/")], carries: true, shared: shared)
        #expect(rows.map(\.title) == [".drakkar/workspace/", "docs/", ".env*", ".claude/", "Vendor/", "CLAUDE.md"])
        #expect(rows.map(\.isShared) == [true, true, true, false, false, false])
        // Shared, `.drakkar/workspace/` stands there only.
        #expect(rows.filter { $0.kind == .scripts }.count == 1)
    }

    @Test("A line keeps its place when its mode changes; lines added go last")
    func keepsPlace() {
        let loaded = Self.rows([Self.copied("Vendor/"), Self.synced("docs")])
        let order = loaded.map(\.orderKey)
        #expect(loaded.map(\.title) == [".claude/", "docs/", "Vendor/", "CLAUDE.md"])
        let lines = [Self.synced("Vendor"), Self.copied("docs/"), Self.copied(".claude"), Self.copied("notes/")]
        let edited = Self.rows(lines, order: order)
        #expect(edited.map(\.title) == [".claude/", "docs/", "Vendor/", "CLAUDE.md", "notes/"])
        #expect(edited.map(\.mode) == [.copy, .copy, .sync, .sync, .copy])
        // Reopened, the list is in the usual order again.
        let reopened = Self.rows(lines)
        #expect(reopened.map(\.title) == [".claude/", "docs/", "notes/", "Vendor/", "CLAUDE.md"])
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
        WorkspaceSettingsForm.setMode(.sync, of: try #require(row), in: &draft)
        #expect(draft.rows == [Self.copied("notes/")])
    }

    @Test("A synced root git neither tracks nor ignores shows with Ignore on this Mac; copied, by its own files")
    func visibleToGit() throws {
        var facts = Self.presets
        facts.presets[2] = PresetFacts(preset: facts.presets[2].preset, exists: true, isIgnored: false)
        facts.visibleToGit = ["CLAUDE.local.md", "notes"]
        let rows = Self.rows([Self.copied("Vendor/"), Self.synced("notes"), Self.copied("one*")], facts: facts)
        #expect(rows.map(\.title) == [".claude/", "notes/", "Vendor/", "CLAUDE.local.md", "CLAUDE.md", "one*"])
        #expect(rows.map(\.isVisibleToGit) == [false, true, false, true, false, false])
        #expect(rows[3].mode == .sync && !rows[3].canSync)
        // Copied, the line is asked about by the files it brings, which git does not see here.
        let copied = Self.rows([Self.copied("CLAUDE.local.md")], facts: facts)
        #expect(copied.first { $0.title == "CLAUDE.local.md" }?.isVisibleToGit == false)
        // Ignored once Ignore on this Mac wrote it to info/exclude: a plain synced line.
        facts.presets[2].isIgnored = true
        facts.visibleToGit = []
        let ignored = try #require(Self.rows([], facts: facts).first { $0.title == "CLAUDE.local.md" })
        #expect(!ignored.isVisibleToGit && ignored.canSync)
        let notes = try #require(rows.first { $0.title == "notes/" })
        #expect(
            WorkspaceSettingsForm.visibleToGitWarning(notes) == "Visible to git: new workspaces don\u{2019}t get it"
        )
        #expect(WorkspaceSettingsForm.ignoreTitle == "Ignore on this Mac")
        #expect(
            WorkspaceSettingsForm.ignoreHint(for: notes)
                == "Adds it to .git/info/exclude on this Mac; nothing is committed"
        )
    }

    @Test("No line parts a folder from the lines inside it, nor those from each other; the next top line is parted")
    func folderBlock() {
        func row(_ title: String, depth: Int) -> WorkspaceCopyRow {
            var row = WorkspaceCopyRow(pattern: title, title: title, kind: .line)
            row.depth = depth
            return row
        }
        let rows = [
            row(".claude/", depth: 0), row("settings.local.json", depth: 1), row("skills/", depth: 1),
            row("docs/", depth: 0), row(".env", depth: 0),
        ]
        let parted = rows.indices.map { WorkspaceSettingsForm.partsFromNext($0, of: rows) }
        #expect(parted == [false, false, true, true, true])
    }

    @Test("A synced line an agent saved while git sees it waits for the user; the user's own line does not")
    func awaitsAllow() throws {
        var facts = Self.presets
        facts.visibleToGit = ["notes", ".env"]
        facts.awaitingAllow = [".env"]
        let rows = Self.rows([Self.synced("notes"), Self.synced(".env"), Self.copied("Vendor/")], facts: facts)
        let env = try #require(rows.first { $0.title == ".env" })
        let notes = try #require(rows.first { $0.title == "notes/" })
        #expect(env.isVisibleToGit && env.awaitsAllow)
        #expect(notes.isVisibleToGit && !notes.awaitsAllow)
        #expect(WorkspaceSettingsForm.visibleToGitWarning(env) == "Waits for you: git sees it")
        // Copied, a synced line's mark makes it wait for nothing.
        let copied = Self.rows([Self.copied(".env")], facts: facts)
        #expect(copied.first { $0.title == ".env" }?.awaitsAllow == false)
    }

    @Test("A copied line git sees: one path or a pattern, the user's or an agent's, each in its own words")
    func copiedVisibleToGit() throws {
        var facts = Self.presets
        facts.copyVisibleToGit = [
            "notes/": ["notes/todo.md"], ".env.testing": [".env.testing"], ".env*": [".env.testing", ".env.local"],
            "one*": ["one.txt"], "config/*.local.php": ["config/app.local.php"],
        ]
        facts.copyAwaitingAllow = [".env.testing", "config/*.local.php"]
        let lines = ["notes/", ".env.testing", ".env*", "one*", "config/*.local.php", "Vendor/"].map(Self.copied)
        let rows = Self.rows(lines, facts: facts)
        func row(_ title: String) throws -> WorkspaceCopyRow { try #require(rows.first { $0.title == title }) }
        func warning(_ title: String) throws -> String { WorkspaceSettingsForm.visibleToGitWarning(try row(title)) }
        func hint(_ title: String) throws -> String { WorkspaceSettingsForm.ignoreHint(for: try row(title)) }

        #expect(try row("Vendor/").isVisibleToGit == false)
        #expect(try row(".env*").visiblePaths == [".env.testing", ".env.local"])
        #expect(try row(".env.testing").awaitsAllow && !(try row(".env*").awaitsAllow))
        #expect(try warning("notes/") == "Visible to git: workspaces show it as uncommitted")
        #expect(try warning(".env.testing") == "Waits for you: git sees it")
        #expect(try warning(".env*") == "2 files visible to git: uncommitted in workspaces")
        #expect(try warning("one*") == "1 file visible to git: uncommitted in workspaces")
        // A pattern inside a path is a pattern too.
        #expect(try warning("config/*.local.php") == "Waits for you: git sees 1 file")
        #expect(try hint("notes/") == WorkspaceSettingsForm.ignoreHint)
        #expect(try hint(".env.testing") == WorkspaceSettingsForm.ignoreHint)
        #expect(
            try hint(".env*")
                == "Adds .env.testing and .env.local to .git/info/exclude on this Mac; nothing is committed"
        )
        #expect(try hint("one*") == "Adds one.txt to .git/info/exclude on this Mac; nothing is committed")

        facts.copyAwaitingAllow = [".env*"]
        facts.copyVisibleToGit[".env*"] = (1...7).map { ".env.\($0)" }
        let many = try #require(Self.rows([Self.copied(".env*")], facts: facts).first { $0.title == ".env*" })
        #expect(WorkspaceSettingsForm.visibleToGitWarning(many) == "Waits for you: git sees 7 files")
        #expect(
            WorkspaceSettingsForm.ignoreHint(for: many)
                == "Adds .env.1, .env.2, .env.3, .env.4, .env.5 and 2 more to .git/info/exclude on this Mac; "
                + "nothing is committed"
        )
        facts.copyVisibleToGit[".env*"] = [".env.1", ".env.2", ".env.3"]
        let three = try #require(Self.rows([Self.copied(".env*")], facts: facts).first { $0.title == ".env*" })
        #expect(
            WorkspaceSettingsForm.ignoreHint(for: three)
                == "Adds .env.1, .env.2 and .env.3 to .git/info/exclude on this Mac; nothing is committed"
        )
    }

    @Test("Switching a mode: a folder keeps its / when copied again; an implicit preset becomes a line")
    func switchMode() throws {
        var draft = Self.draft(copy: ["Vendor/"])
        var vendor = try #require(Self.rows(draft.rows).first { $0.title == "Vendor/" })
        WorkspaceSettingsForm.setMode(.sync, of: vendor, in: &draft)
        #expect(draft.rows == [Self.synced("Vendor")])
        vendor = try #require(Self.rows(draft.rows).first { $0.title == "Vendor/" })
        WorkspaceSettingsForm.setMode(.copy, of: vendor, in: &draft)
        #expect(draft.rows == [Self.copied("Vendor/")])

        let claude = try #require(Self.rows(draft.rows).first { $0.title == ".claude/" })
        WorkspaceSettingsForm.setMode(.copy, of: claude, in: &draft)
        #expect(draft.rows.last == Self.copied(".claude"))
        #expect(Self.rows(draft.rows).first { $0.title == ".claude/" }?.mode == .copy)
    }

    @Test("A removed preset is suggested; adding it makes a synced line at the end")
    func suggestions() throws {
        var draft = Self.draft(copy: ["Vendor/"], removed: ["CLAUDE.md", ".claude"])
        #expect(Self.rows(draft.rows, removed: draft.removedPresets).map(\.title) == ["Vendor/"])
        let suggested = WorkspaceSettingsForm.suggestions(disk: Self.disk, list: draft.list)
        #expect(suggested.map(\.title) == ["CLAUDE.md", ".claude/"])
        #expect(suggested.map { $0.preset?.agents.first } == ["claude", "claude"])
        // A preset the project lacks is not suggested.
        #expect(!suggested.contains { $0.title == "CLAUDE.local.md" })

        WorkspaceSettingsForm.addSuggestion(try #require(suggested.last), to: &draft)
        #expect(draft.removedPresets == ["CLAUDE.md"])
        let rows = Self.rows(draft.rows, removed: draft.removedPresets)
        #expect(rows.map(\.title) == [".claude/", "Vendor/"])
        #expect(rows.first?.mode == .sync)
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

    @Test(
        "Files picked in the project are copied lines from the root; what the list shows already and .drakkar/workspace/ are not"
    )
    func picked() {
        let root = URL(filePath: "/tmp/shop/", directoryHint: .isDirectory)
        var draft = Self.draft(copy: ["Vendor/", "/build/"])
        let urls = [
            root.appending(path: "docs", directoryHint: .isDirectory),
            root.appending(path: ".env.local"),
            root.appending(path: "config/app.json"),
            root.appending(path: "Vendor", directoryHint: .isDirectory),
            root.appending(path: "build", directoryHint: .isDirectory),
            root.appending(path: ".claude", directoryHint: .isDirectory),
            root.appending(path: ".drakkar", directoryHint: .isDirectory),
            root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory),
            URL(filePath: "/tmp/elsewhere/a.txt"),
        ]
        WorkspaceSettingsForm.addPicked(urls, root: root, to: &draft)
        #expect(
            draft.rows == [
                Self.copied("Vendor/"), Self.copied("/build/"), Self.copied("/docs/"), Self.copied("/.env.local"),
                Self.copied("config/app.json"),
            ]
        )
        // Of the shared lines, what each machine keeps its own is left out.
        let own = [root.appending(path: ".claude/settings.local.json"), root.appending(path: "notes.md")]
        WorkspaceSettingsForm.addPicked(own, root: root, to: &draft, shared: true) {
            Self.agents.machineOwn($0) != nil
        }
        #expect(draft.sharedRows.map(\.path) == ["/notes.md"])
    }

    @Test("A file picked in a folder whose name only starts with the project's is outside the project")
    func pickedBesideTheRoot() {
        let root = URL(filePath: "/tmp/shop")
        var draft = Self.draft(copy: [])
        let urls = [
            URL(filePath: "/tmp/shop2/a.txt"),
            URL(filePath: "/tmp/shop/notes.md"),
            URL(filePath: "/tmp/shop/../shop2/b.txt"),
        ]
        WorkspaceSettingsForm.addPicked(urls, root: root, to: &draft)
        #expect(draft.rows == [Self.copied("/notes.md")])
    }

    /// A line of a group as ``WorkspaceSettingsForm/arranged(_:order:)`` takes it: a folder ends with `/`.
    private static func line(_ path: String) -> WorkspaceCopyRow {
        WorkspaceCopyRow(pattern: path, title: path, kind: path == ".drakkar/workspace/" ? .scripts : .line)
    }

    @Test("Folders, then files, by name ignoring case, dotted first; a line in another's folder stands under it")
    func arranged() {
        let shared = ["notes.md", "prompts/", "TODO.md", ".ai/", "prompts/review.md", "prompts/a/", "prompts/a/B.md"]
        let rows = WorkspaceSettingsForm.arranged(shared.map(Self.line), order: nil)
        #expect(
            rows.map(\.title) == [
                ".ai/", "prompts/", "prompts/a/", "prompts/a/B.md", "prompts/review.md", "notes.md", "TODO.md",
            ]
        )
        #expect(rows.map(\.shownName) == [".ai/", "prompts/", "a/", "B.md", "review.md", "notes.md", "TODO.md"])
        #expect(rows.map(\.depth) == [0, 0, 1, 2, 1, 0, 0])

        let own = [
            ".claude/", "CLAUDE.local.md", "docs/", ".drakkar/workspace/", ".claude/settings.local.json", "vendor/",
            "node_modules/", ".env", ".env.testing", "Apps/",
        ]
        let ownRows = WorkspaceSettingsForm.arranged(own.map(Self.line), order: nil)
        #expect(
            ownRows.map(\.shownName) == [
                ".claude/", "settings.local.json", ".drakkar/workspace/", "Apps/", "docs/", "node_modules/", "vendor/",
                ".env", ".env.testing", "CLAUDE.local.md",
            ]
        )
        #expect(ownRows.map(\.depth) == [0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test(
        "While the card is open the lines keep their places: one added goes last, under its folder only right after it"
    )
    func arrangedKeepsPlaces() {
        let lines = ["prompts/", "prompts/review.md", "notes.md"].map(Self.line)
        let order = WorkspaceSettingsForm.arranged(lines, order: nil).map(\.orderKey)
        let added = WorkspaceSettingsForm.arranged(
            lines + [Self.line("prompts/new.md"), Self.line(".ai/")],
            order: order
        )
        #expect(added.map(\.title) == ["prompts/", "prompts/review.md", "notes.md", "prompts/new.md", ".ai/"])
        #expect(added.map(\.depth) == [0, 1, 0, 0, 0])
        #expect(added.map(\.shortName) == [nil, "review.md", nil, nil, nil])
        // Its folder gone, a line stands at the top by its whole path.
        let removed = WorkspaceSettingsForm.arranged(Array(lines.dropFirst()), order: order)
        #expect(removed.map(\.shownName) == ["prompts/review.md", "notes.md"])
        // Opened again, each stands in its place.
        let reopened = WorkspaceSettingsForm.arranged(lines + [Self.line("prompts/new.md")], order: nil)
        #expect(reopened.map(\.shownName) == ["prompts/", "new.md", "review.md", "notes.md"])
    }

    @Test("What a line says: tag, what it finds, the modes and × on hover")
    func texts() {
        #expect(WorkspaceSettingsForm.matchText(.files(2)) == "2 files")
        #expect(WorkspaceSettingsForm.matchText(.files(1)) == "1 file")
        #expect(WorkspaceSettingsForm.matchText(.folder) == "folder")
        #expect(WorkspaceSettingsForm.matchText(.notFound) == "not found")
        #expect(Self.rows([Self.copied("gone/")]).first { $0.title == "gone/" }?.meta == "not found")
        #expect(
            WorkspaceSettingsForm.modeHint(.copy) == "Copied when a workspace or agent copy is made; edits stay there"
        )
        #expect(
            WorkspaceSettingsForm.modeHint(.sync)
                == "A workspace brings edits back on Merge; agent copies share its files"
        )
        #expect(
            WorkspaceSettingsForm.tagHint(
                SyncPreset(path: "CLAUDE.md", agents: ["claude"], readers: ["Claude Code"], isFolder: false)
            ) == "Claude Code reads it"
        )
        let rows = Self.rows([Self.copied("Vendor/")])
        #expect(
            WorkspaceSettingsForm.removeHint(rows[0])
                == "Stop syncing .claude/: new workspaces won't get it unless it's in git"
        )
        #expect(WorkspaceSettingsForm.removeHint(rows[1]) == "Stop copying Vendor/")
        #expect(WorkspaceSettingsForm.suggestionHint == "Adds it as sync")
        #expect(WorkspaceSettingsForm.chooseFilesTitle == "Choose file or folder…")
    }

    @Test("The caption under the list's name says where the list comes from")
    func caption() {
        #expect(
            WorkspaceSettingsForm.copySource(
                fromRepository: false,
                copyListFiles: AgentDefinitions.known.registry.copyListFiles
            )
                == "Also reads .worktreeinclude if there is one."
        )
        #expect(
            WorkspaceSettingsForm.copySource(
                fromRepository: true,
                copyListFiles: AgentDefinitions.known.registry.copyListFiles
            )
                == "The list comes from the repository: .drakkar/workspace/workspace.json or .worktreeinclude."
        )
        #expect(WorkspaceSettingsForm.copySource(fromRepository: false, copyListFiles: []).isEmpty)
    }

    @Test("On several machines the own files say who gets them, then where the list comes from")
    func machinesCaption() {
        let files = AgentDefinitions.known.registry.copyListFiles
        #expect(
            WorkspaceSettingsForm.ownGroupCaption("HardBox", fromRepository: false, copyListFiles: files)
                == "Only HardBox's workspaces get these. Also reads .worktreeinclude if there is one."
        )
        #expect(
            WorkspaceSettingsForm.ownGroupCaption("this Mac", fromRepository: false, copyListFiles: [])
                == "Only this Mac's workspaces get these."
        )
        #expect(WorkspaceSettingsForm.ownGroupTitle("This Mac") == "Only on This Mac")
        // What copy and sync do moves behind ⓘ.
        #expect(
            WorkspaceSettingsForm.copyHelp == [
                "Copy: made once, edits stay. Sync: edits come back on Merge; agent copies use the original.",
                "Folders are cloned on APFS: no extra space, a big one takes a few seconds.",
            ]
        )
    }
}

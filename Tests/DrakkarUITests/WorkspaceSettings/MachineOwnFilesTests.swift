import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: what each machine keeps its own never goes to the files on every machine", .hangGuard)
struct MachineOwnFilesTests {
    /// sundial on this Mac and on HardBox, each a checkout of its own on this Mac with the same app: `.claude/` holds
    /// only `settings.local.json` on both and an agent's copy in `worktrees/` on this Mac.
    private struct Fixture {
        let benches: [BenchProject]
        /// Kept for the stores, which hold it weakly.
        let app: AppStore

        var mac: ProjectStore { benches[0].store }
        var box: ProjectStore { benches[1].store }

        var machines: [WorkspaceSettingsMachine] {
            [
                WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
                WorkspaceSettingsMachine(name: "HardBox", isThisMac: false, store: box),
            ]
        }

        func write(_ text: String, to path: String, on store: ProjectStore) throws {
            let file = store.project.root.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: file)
        }

        /// The card on this Mac, once it and the folders of `.claude/` on both machines are read.
        func card() async -> WorkspaceSettingsMachines {
            let card = WorkspaceSettingsMachines(project: mac, machines: machines)
            await card.firstRead()
            await card.readParts()
            return card
        }

        func remove() {
            benches.forEach { $0.remove() }
        }
    }

    private func fixture() throws -> Fixture {
        let benches = try (0..<2).map { _ in try BenchProject(name: "sundial") }
        let thisMac = LocalHost.inProcess(trash: { _ in })
        Task { _ = try? await thisMac.client.connect(over: await thisMac.connect()) }
        let app = AppStore(
            services: benches[0].store.services,
            thisMac: thisMac,
            commandShortcut: Keymap.keys(ofNamed:in:)
        )
        for bench in benches { bench.store.app = app }
        let fixture = Fixture(benches: benches, app: app)
        for store in [fixture.mac, fixture.box] {
            try fixture.write("{}\n", to: ".claude/settings.local.json", on: store)
            let shown = store.workspaceSettings()
            store.saveWorkspaceSettings(
                setup: nil,
                teardown: nil,
                copy: [Self.local.pattern, ".env"],
                shown: shown
            )
        }
        try fixture.write("gitdir: /elsewhere\n", to: ".claude/worktrees/agent-a1b2c3d/.git", on: fixture.mac)
        return fixture
    }

    private static let local = WorkspaceCopyRow(
        pattern: ".claude/settings.local.json",
        title: ".claude/settings.local.json",
        kind: .line
    )

    private static let claude = WorkspaceCopyRow(pattern: ".claude", title: ".claude/", kind: .line, mode: .sync)

    @Test("settings.local.json is refused by the form: no Share, no drop; any other line goes")
    func refusesMachineOwn() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = await fixture.card()
        let form = card.form
        #expect(form.machineOwn(Self.local) == .ownPart(ClaudeAgent.settingsFolder, name: "settings.local.json"))
        #expect(!form.canShare(Self.local))
        #expect(!card.canDrop(Self.local))
        form.move(Self.local, shared: true)
        card.askToShare(Self.local)
        #expect(!form.isSharedLine(Self.local.pattern))
        #expect(form.copyLines.contains(Self.local.pattern))
        #expect(card.pendingQuestion == nil)
        // An agent's copies and git's own folder go nowhere either.
        for path in [".claude/worktrees/", ".git/hooks/"] {
            #expect(!form.canShare(WorkspaceCopyRow(pattern: path, title: path, kind: .line)))
        }
        let env = WorkspaceCopyRow(pattern: ".env", title: ".env", kind: .line)
        #expect(form.machineOwn(env) == nil && form.canShare(env) && card.canDrop(env))
        form.move(env, shared: true)
        #expect(form.isSharedLine(".env"))
    }

    @Test("Shared by older settings, settings.local.json still goes back with Keep on this machine only")
    func keepsOldShared() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        for store in [fixture.mac, fixture.box] {
            store.saveSharedCopyList(SharedCopyList(copy: [Self.local.pattern]))
        }
        let card = await fixture.card()
        let shared = try #require(card.form.sharedRows.first { $0.pattern == Self.local.pattern })
        #expect(card.canDrop(shared))
        card.form.move(shared, shared: false)
        #expect(!card.form.isSharedLine(Self.local.pattern))
        #expect(card.form.ownRows.contains { $0.pattern == Self.local.pattern })
    }

    @Test("A .claude/ with only each machine's own: no drop, a line naming what is in it; something new is offered")
    func nothingToShare() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = await fixture.card()
        let claude = card.form.ownRows.first { $0.pattern == ".claude" } ?? Self.claude
        #expect(card.partChoices(of: ClaudeAgent.settingsFolder).isEmpty)
        #expect(card.nothingToShare(of: claude) == ["settings.local.json", "worktrees/"])
        #expect(!card.canDrop(claude))
        #expect(card.partsToShare(of: claude) == nil)
        // Nothing else of the own files says it.
        #expect(card.nothingToShare(of: WorkspaceCopyRow(pattern: ".env", title: ".env", kind: .line)) == nil)

        try fixture.write("Build it.\n", to: ".claude/skills/build/SKILL.md", on: fixture.box)
        let other = await fixture.card()
        #expect(other.nothingToShare(of: claude) == nil)
        #expect(other.canDrop(claude))
        // All of it shared: a drop would open Share parts of .claude/ with nothing to tick.
        other.form.sharePart(".claude/skills")
        #expect(other.nothingToShare(of: claude) == nil)
        #expect(!other.canDrop(claude))
        // What each machine keeps its own is never shared as a part either.
        other.form.sharePart(".claude/settings.local.json")
        #expect(!other.form.isSharedLine(".claude/settings.local.json"))
    }

    @Test("What the line under .claude/, the greyed-out items and the name's tooltip say")
    func words() {
        #expect(
            WorkspaceSettingsForm.nothingToShareNote(["settings.local.json", "worktrees/"])
                == "Nothing to share yet: settings.local.json and worktrees/ stay on each machine."
        )
        #expect(
            WorkspaceSettingsForm.nothingToShareNote(["settings.local.json"])
                == "Nothing to share yet: settings.local.json stays on each machine."
        )
        #expect(WorkspaceSettingsForm.nothingToShareNote([]) == "Nothing to share yet.")
        #expect(WorkspaceSettingsForm.nothingToShareItemNote == "nothing to share")
        #expect(WorkspaceSettingsForm.machineOwnItemNote == "each machine's own")
        let folder = ClaudeAgent.settingsFolder
        #expect(
            WorkspaceSettingsForm.machineOwnHint(.ownPart(folder, name: "settings.local.json"), isFolder: false)
                == "settings.local.json is Claude Code's own on each machine: its permissions and paths."
        )
        #expect(
            WorkspaceSettingsForm.machineOwnHint(.ownPart(folder, name: "checkpoints"), isFolder: true)
                == "checkpoints/ is Claude Code's own on each machine."
        )
        #expect(
            WorkspaceSettingsForm.machineOwnHint(.git, isFolder: true) == "Git's own folder is each machine's own."
        )
    }
}

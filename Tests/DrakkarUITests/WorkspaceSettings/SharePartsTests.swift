import AppKit
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: Share parts of .claude/ on a project on several machines", .hangGuard)
struct SharePartsTests {
    /// sundial on this Mac and on HardBox, each a checkout of its own on this Mac with the same app: `.claude/` holds
    /// `agents/` on both, different, `commands/` and `settings.local.json` on this Mac, `skills/` on HardBox.
    private struct Fixture {
        let benches: [BenchProject]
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
        app.sharedFiles.standIns[SharedFilesRunner.key(of: benches[0].store)] = [
            SharedFilesMachine(id: "mac", name: "This Mac", isThisMac: true, store: benches[0].store),
            SharedFilesMachine(id: "box", name: "HardBox", isThisMac: false, store: benches[1].store),
        ]
        let fixture = Fixture(benches: benches, app: app)
        try fixture.write("{}\n", to: ".claude/settings.local.json", on: fixture.mac)
        try fixture.write("Review it.\n", to: ".claude/agents/reviewer.md", on: fixture.mac)
        try fixture.write("Ship it.\n", to: ".claude/commands/ship.md", on: fixture.mac)
        try fixture.write("gitdir: /elsewhere\n", to: ".claude/worktrees/agent-a1b2c3d/.git", on: fixture.mac)
        try fixture.write("Build it.\n", to: ".claude/skills/build/SKILL.md", on: fixture.box)
        try fixture.write("Review it closely.\n", to: ".claude/agents/reviewer.md", on: fixture.box)
        return fixture
    }

    /// The row of `.claude/` among the machine's own files of `card`.
    private func claudeRow(of card: WorkspaceSettingsMachines) -> WorkspaceCopyRow {
        card.form.ownRows.first { $0.pattern == ".claude" }
            ?? WorkspaceCopyRow(pattern: ".claude", title: ".claude/", kind: .line, mode: .sync)
    }

    @Test("The link under .claude/ names the folders no machine shares yet, without slashes, joined with and")
    func linkWords() {
        #expect(
            WorkspaceSettingsForm.sharePartsLink(["skills", "agents", "commands"])
                == "Share skills, agents and commands with all machines"
        )
        #expect(
            WorkspaceSettingsForm.sharePartsLink(["agents", "commands"])
                == "Share agents and commands with all machines"
        )
        #expect(WorkspaceSettingsForm.sharePartsLink(["commands"]) == "Share commands with all machines")
        #expect(
            WorkspaceSettingsForm.sharePartsHint(".claude/")
                == "Picks folders and files of .claude/ to keep the same on every machine"
        )
        #expect(
            WorkspaceSettingsForm.sharePartsLink(["skills", "agents", "commands", "hooks", "settings.json"])
                == "Share skills, agents, commands and 2 more with all machines"
        )
        let part = SharePart(
            path: ".claude/agents",
            name: "agents",
            isFolder: true,
            machines: ["This Mac", "HardBox"],
            isShared: false
        )
        #expect(WorkspaceSettingsForm.sharePartWhere(part) == "on This Mac and HardBox")
        var shared = part
        shared.isShared = true
        #expect(WorkspaceSettingsForm.sharePartWhere(shared) == "shared")
    }

    @Test("The link names the folders any machine has, those shared drop out, and it goes once all are shared")
    func linkFollowsTheMachines() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = await fixture.card()
        let row = claudeRow(of: card)
        // skills/ is only on HardBox, still offered.
        #expect(card.partsToShare(of: row)?.map(\.name) == ["skills", "agents", "commands"])
        // Nothing else of the own files nor of one machine offers it.
        #expect(card.partsToShare(of: WorkspaceCopyRow(pattern: ".env", title: ".env", kind: .line)) == nil)
        let alone = WorkspaceSettingsMachines(project: fixture.mac, machines: [fixture.machines[0]])
        await alone.firstRead()
        #expect(alone.partsToShare(of: row) == nil)

        card.form.sharePart(".claude/skills")
        #expect(card.partsToShare(of: row)?.map(\.name) == ["agents", "commands"])
        card.form.sharePart(".claude/agents")
        card.form.sharePart(".claude/commands")
        #expect(card.partsToShare(of: row) == nil)

        // A folder that shows up later on either machine is offered once read again.
        try fixture.write("Plan it.\n", to: ".claude/skills/plan/SKILL.md", on: fixture.mac)
        let other = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        await other.firstRead()
        await other.readParts()
        #expect(other.partsToShare(of: row)?.map(\.name) == ["skills", "agents", "commands"])
        #expect(other.partChoices(of: ClaudeAgent.settingsFolder).first?.machines == ["This Mac", "HardBox"])
    }

    @Test("Anything new directly in .claude/ on any machine is offered; what each machine keeps its own never is")
    func offersWhatTheMachinesHave() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try fixture.write("echo ok\n", to: ".claude/hooks/check.sh", on: fixture.box)
        try fixture.write("{}\n", to: ".claude/settings.json", on: fixture.mac)
        try fixture.write("[]\n", to: ".claude/scheduled_tasks.json", on: fixture.mac)
        try fixture.write("x", to: ".claude/.DS_Store", on: fixture.mac)
        try fixture.write("[core]\n", to: ".claude/.git/config", on: fixture.mac)
        // A git worktree right in .claude/, under a name no adapter knows.
        try fixture.write("gitdir: /elsewhere\n", to: ".claude/scratch-copy/.git", on: fixture.box)
        let card = await fixture.card()
        let parts = card.partChoices(of: ClaudeAgent.settingsFolder)
        #expect(parts.map(\.shownName) == ["skills/", "agents/", "commands/", "hooks/", "settings.json"])
        #expect(
            parts.map(\.machines) == [["HardBox"], ["This Mac", "HardBox"], ["This Mac"], ["HardBox"], ["This Mac"]]
        )
        let left = card.partsToShare(of: claudeRow(of: card))
        let link = left.map { WorkspaceSettingsForm.sharePartsLink($0.map(\.name)) }
        #expect(link == "Share skills, agents, commands and 2 more with all machines")
        #expect(card.sharedSuggestions.map(\.title).suffix(2) == [".claude/hooks/", ".claude/settings.json"])

        card.answer(
            SharePartsQuestion(folder: ClaudeAgent.settingsFolder, parts: parts, ticked: []),
            with: [
                ".claude/hooks", ".claude/settings.json",
            ]
        )
        #expect(await eventually { card.form.sharedRows.count == 2 })
        // hooks/ is on HardBox only, yet shows as the folder it is.
        #expect(card.form.sharedRows.map(\.title) == [".claude/hooks/", ".claude/settings.json"])
        #expect(card.form.sharedRows.allSatisfy { $0.preset?.agent == "claude" })
    }

    @Test("Share with all machines of .claude/ asks which folders, skills/ ticked; Share takes them, .claude/ stays")
    func shareAsksWhichFolders() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = await fixture.card()
        let row = claudeRow(of: card)
        card.askToShare(row)
        let question = try #require(await eventually { card.pendingParts != nil } ? card.pendingParts : nil)
        #expect(question.parts.map(\.name) == ["skills", "agents", "commands"])
        #expect(
            question.parts.map(WorkspaceSettingsForm.sharePartWhere) == [
                "on HardBox", "on This Mac and HardBox", "on This Mac",
            ]
        )
        #expect(question.ticked == [".claude/skills"])

        var answers: [[String]?] = []
        let dialog = SharePartsDialog.make(question) { answers.append($0) }
        let texts = subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
        for text in [
            "Share parts of", ".claude/", "The whole folder holds each machine's own settings and agent copies.",
            "The rest of .claude/ stays each machine's own.", "on HardBox",
        ] {
            #expect(texts.contains(text), "\(texts)")
        }
        let boxes = subtree(dialog).compactMap { $0 as? Checkbox }
        #expect(boxes.map { $0.accessibilityLabel() } == ["skills/", "agents/", "commands/"])
        #expect(boxes.map(\.isOn) == [true, false, false])
        let share = try #require(subtree(dialog).compactMap { $0 as? ChromeButton }.first { $0.title == "Share" })
        #expect(share.isEnabled)
        _ = boxes[0].accessibilityPerformPress()
        #expect(!share.isEnabled)
        dialog.onDefault?()
        #expect(answers.isEmpty)
        _ = boxes[0].accessibilityPerformPress()
        _ = boxes[2].accessibilityPerformPress()
        dialog.onDefault?()
        #expect(answers == [[".claude/skills", ".claude/commands"]])

        card.answer(question, with: [".claude/skills", ".claude/commands"])
        #expect(await eventually { card.form.sharedRows.count == 2 })
        let shared = card.form.sharedRows
        #expect(shared.map(\.title) == [".claude/skills/", ".claude/commands/"])
        #expect(shared.allSatisfy { $0.mode == .sync && $0.preset?.agent == "claude" })
        #expect(card.pendingParts == nil && card.pendingQuestion == nil)
        #expect(card.partsToShare(of: row)?.map(\.name) == ["agents"])

        // Open again: skills/ ticked and grey, shared; nothing new ticked, Share grey.
        card.askToShare(row)
        let again = try #require(await eventually { card.pendingParts != nil } ? card.pendingParts : nil)
        #expect(again.parts.map(\.isShared) == [true, false, true])
        #expect(again.ticked.isEmpty)
        let reopened = SharePartsDialog.make(again) { _ in }
        let ticks = subtree(reopened).compactMap { $0 as? Checkbox }
        #expect(ticks.map(\.isOn) == [true, false, true])
        #expect(ticks.map(\.isEnabled) == [false, true, false])
        #expect(!ticks[0].accessibilityPerformPress())
        #expect(ticks[0].isOn)
        let texts2 = subtree(reopened).compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(texts2.filter { $0 == "shared" }.count == 2, "\(texts2)")
        let share2 = try #require(subtree(reopened).compactMap { $0 as? ChromeButton }.first { $0.title == "Share" })
        #expect(!share2.isEnabled)
        card.answer(again, with: nil)
        #expect(card.pendingParts == nil)

        #expect(card.save())
        let settings = fixture.mac.workspaceSettings()
        #expect(settings.shared.sync == [".claude/skills", ".claude/commands"])
        // .claude/ stays this Mac's own, synced as before.
        #expect(settings.own.syncedRoots.contains(".claude"))
        #expect(fixture.box.workspaceSettings().shared.sync == [".claude/skills", ".claude/commands"])
    }

    @Test("A folder that differs on the machines asks which version stays after Share; one the same goes at once")
    func differingFolderAsks() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = await fixture.card()
        card.askToShare(claudeRow(of: card))
        let question = try #require(await eventually { card.pendingParts != nil } ? card.pendingParts : nil)
        card.answer(question, with: [".claude/agents", ".claude/commands"])
        let asked = try #require(await eventually { card.pendingQuestion != nil } ? card.pendingQuestion : nil)
        #expect(
            WorkspaceSettingsForm.shareQuestionTitle(asked.row.title, machines: asked.versions.map(\.name))
                == ".claude/agents/ differs on This Mac and HardBox"
        )
        #expect(card.form.sharedRows.map(\.title) == [".claude/commands/"])
        card.answer(asked, with: asked.versions[1])
        #expect(card.form.sharedRows.map(\.title) == [".claude/commands/", ".claude/agents/"])
        #expect(card.chosenVersions[".claude/agents"] == "box")
    }

    @Test("Add file or folder of the files on every machine suggests the same folders, any machine having them")
    func addSuggestsTheSameFolders() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = await fixture.card()
        #expect(card.sharedSuggestions.map(\.title) == [".claude/skills/", ".claude/agents/", ".claude/commands/"])
        #expect(card.sharedSuggestions.allSatisfy { $0.mode == .sync && $0.preset?.agent == "claude" })
        card.form.sharePart(".claude/skills")
        #expect(card.sharedSuggestions.map(\.title) == [".claude/agents/", ".claude/commands/"])
        // On one machine: the folders it has.
        let alone = WorkspaceSettingsMachines(project: fixture.box, machines: [fixture.machines[1]])
        await alone.firstRead()
        await alone.readParts()
        #expect(alone.sharedSuggestions.map(\.title) == [".claude/skills/", ".claude/agents/"])
    }

    @Test("Dragging .claude/ to the files on every machine and Add of it there ask which folders too")
    func dragAndAddAsk() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let card = await fixture.card()
        let folder = try #require(card.form.settingsFolder(at: fixture.mac.project.root.appending(path: ".claude")))
        #expect(folder == ClaudeAgent.settingsFolder)
        #expect(card.form.settingsFolder(at: fixture.mac.project.root.appending(path: ".claude/agents")) == nil)
        // A drop goes through Share with all machines, as the menu does.
        card.askToShare(claudeRow(of: card))
        #expect(await eventually { card.pendingParts?.folder == folder })
        #expect(card.form.sharedRows.isEmpty)
    }

    private func subtree(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + subtree($0) } }
}

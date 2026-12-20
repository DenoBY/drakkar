import AppKit
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: files on every machine kept the same by themselves", .hangGuard)
struct SharedFilesTests {
    /// sundial on this Mac and on HardBox, each a checkout of its own on this Mac with the same app; what goes to the
    /// Trash goes to a folder of the test.
    private struct Fixture {
        let benches: [BenchProject]
        let app: AppStore
        let trash: URL

        var mac: ProjectStore { benches[0].store }
        var box: ProjectStore { benches[1].store }
        var runner: SharedFilesRunner { app.sharedFiles }

        /// The two machines as the runner and the card know them, HardBox answering or not.
        func standIn(boxReachable: Bool = true) {
            runner.standIns[SharedFilesRunner.key(of: mac)] = [
                SharedFilesMachine(id: "mac", name: "This Mac", isThisMac: true, store: mac),
                SharedFilesMachine(id: "box", name: "HardBox", isThisMac: false, store: box, isReachable: boxReachable),
            ]
        }

        var machines: [WorkspaceSettingsMachine] {
            [
                WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
                WorkspaceSettingsMachine(name: "HardBox", isThisMac: false, store: box),
            ]
        }

        /// Shares `lines` on both machines, as the replica of the shared settings would.
        func share(_ lines: SharedCopyList) {
            for store in [mac, box] { store.settings.saveSharedCopyList(lines) }
        }

        func write(_ text: String, to path: String, on store: ProjectStore) throws {
            let file = store.project.root.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: file)
        }

        func read(_ path: String, on store: ProjectStore) -> String? {
            try? String(contentsOf: store.project.root.appending(path: path), encoding: .utf8)
        }

        /// What went to the Trash, by name.
        var trashed: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: trash.path(percentEncoded: false))) ?? []).sorted()
        }

        /// A file changed on `store`, as its watch tells, and the pass that follows run to its end.
        func changed(on store: ProjectStore) async -> Bool {
            runner.filesChanged(in: store)
            return await settled()
        }

        /// Waits until no pass waits or runs.
        func settled() async -> Bool {
            await eventually { runner.isIdle }
        }

        func remove() {
            benches.forEach { $0.remove() }
            try? FileManager.default.removeItem(at: trash)
        }
    }

    private func fixture() throws -> Fixture {
        let trash = FileManager.default.temporaryDirectory.appending(path: "drakkar-trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let thisMac = LocalHost.inProcess(trash: { item in
            try FileManager.default.moveItem(
                at: item,
                to: trash.appending(path: "\(item.lastPathComponent)-\(UUID().uuidString.prefix(4))")
            )
        })
        Task { _ = try? await thisMac.client.connect(over: await thisMac.connect()) }
        let benches = try BenchProject.sharingApp(["sundial", "sundial"]) { services in
            AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        }
        let app = try #require(benches[0].app)
        app.sharedFiles.debounce = .milliseconds(10)
        let fixture = Fixture(benches: benches, app: app, trash: trash)
        fixture.standIn()
        return fixture
    }

    @Test("A change on either machine reaches the other by itself, with no question")
    func changeGoesBothWays() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["docs"]))
        try fixture.write("one\n", to: "docs/a.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read("docs/a.md", on: fixture.box) == "one\n")

        try fixture.write("two\n", to: "docs/a.md", on: fixture.box)
        #expect(await fixture.changed(on: fixture.box))
        #expect(fixture.read("docs/a.md", on: fixture.mac) == "two\n")
        #expect(fixture.runner.status(of: "docs", in: fixture.mac) == SharedLineStatus())
        // Each machine's baseline is what both hold now.
        let baselines = fixture.app.preferences.preferences(for: fixture.mac.project.root).sharedFilesBaselines?["docs"]
        #expect(Set(baselines?.keys.map(\.self) ?? []) == ["mac", "box"])
        #expect(baselines?["mac"]?.version == baselines?["box"]?.version)
        #expect(fixture.trashed.isEmpty)
    }

    @Test("A file deleted on one machine goes to the Trash on the other")
    func deletionGoesToTrash() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["docs"]))
        try fixture.write("one\n", to: "docs/a.md", on: fixture.mac)
        try fixture.write("keep\n", to: "docs/b.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read("docs/b.md", on: fixture.box) == "keep\n")

        try FileManager.default.removeItem(at: fixture.mac.project.root.appending(path: "docs/a.md"))
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read("docs/a.md", on: fixture.box) == nil)
        #expect(fixture.read("docs/b.md", on: fixture.box) == "keep\n")
        #expect(fixture.trashed.count == 1 && fixture.trashed.first?.hasPrefix("a.md") == true)
    }

    @Test("Changed on both machines: the line waits with a notice and the red bell until Choose, which keeps one")
    func conflictWaitsForChoose() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["notes.md"]))
        try fixture.write("base\n", to: "notes.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read("notes.md", on: fixture.box) == "base\n")

        try fixture.write("mac\n", to: "notes.md", on: fixture.mac)
        try fixture.write("box\n", to: "notes.md", on: fixture.box)
        #expect(await fixture.changed(on: fixture.mac))
        let status = fixture.runner.status(of: "notes.md", in: fixture.mac)
        guard case .conflict(let sides) = status.state else {
            Issue.record("no conflict: \(status)")
            return
        }
        #expect(sides.map(\.name) == ["this Mac", "HardBox"])
        #expect(sides.allSatisfy { $0.modified != nil })
        #expect(WorkspaceSettingsForm.syncText(status) == "changed on this Mac and HardBox")
        // Nothing is overwritten while the user has not chosen.
        #expect(fixture.read("notes.md", on: fixture.mac) == "mac\n")
        #expect(fixture.read("notes.md", on: fixture.box) == "box\n")
        let conflict = try #require(fixture.runner.conflicts.values.first)
        #expect(conflict.title == "notes.md changed on this Mac and HardBox")
        #expect(fixture.app.noticeProblems.contains(.sharedFilesConflict(conflict)))
        let posted = fixture.app.noticeCenter.stacks.values.flatMap(\.self) + fixture.app.noticeCenter.history
        #expect(posted.contains { $0.content == .sharedFiles(conflict) })
        // A change seen again tells nothing new: the notice is not posted twice.
        #expect(await fixture.changed(on: fixture.box))
        let again = fixture.app.noticeCenter.stacks.values.flatMap(\.self) + fixture.app.noticeCenter.history
        #expect(again.filter { $0.content == .sharedFiles(conflict) }.count == 1)

        // Choose, beside the line or on the notice, asks which version every machine keeps; Cancel keeps both.
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        await card.firstRead()
        card.askToChoose(line: "notes.md")
        let cancelled = try #require(card.pendingQuestion)
        card.answer(cancelled, with: nil)
        #expect(card.pendingQuestion == nil)
        #expect(await fixture.settled())
        #expect(fixture.read("notes.md", on: fixture.box) == "box\n")
        #expect(!fixture.runner.conflicts.isEmpty)

        card.askToChoose(line: "notes.md")
        let question = try #require(card.pendingQuestion)
        #expect(question.kind == .choose)
        #expect(question.row.pattern == "notes.md")
        #expect(question.versions.map(\.name) == ["this Mac", "HardBox"])
        #expect(question.versions.map(\.machine) == ["mac", "box"])
        #expect(question.versions.allSatisfy { $0.modified != nil })
        card.answer(question, with: question.versions[1])
        #expect(card.pendingQuestion == nil)
        #expect(await fixture.settled())
        #expect(fixture.read("notes.md", on: fixture.mac) == "box\n")
        #expect(fixture.trashed.count == 1)
        #expect(fixture.runner.conflicts.isEmpty)
        #expect(!fixture.app.noticeProblems.contains { if case .sharedFilesConflict = $0 { true } else { false } })
        #expect(fixture.runner.status(of: "notes.md", in: fixture.mac) == SharedLineStatus())
    }

    @Test("A folder changed on both is named with its /, and Choose ends its conflict")
    func folderConflict() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["docs"]))
        try fixture.write("base\n", to: "docs/a.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        try fixture.write("mac\n", to: "docs/a.md", on: fixture.mac)
        try fixture.write("box\n", to: "docs/a.md", on: fixture.box)
        #expect(await fixture.changed(on: fixture.box))
        #expect(fixture.runner.conflicts.values.map(\.title) == ["docs/ changed on this Mac and HardBox"])
        fixture.runner.choose("docs", of: fixture.mac, on: "mac")
        #expect(await fixture.settled())
        #expect(fixture.read("docs/a.md", on: fixture.box) == "mac\n")
        #expect(fixture.runner.conflicts.isEmpty)
    }

    @Test("A machine that was off says it will sync, and gets what changed once it answers")
    func catchUpAfterOffline() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["notes.md"]))
        try fixture.write("one\n", to: "notes.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))

        fixture.standIn(boxReachable: false)
        try fixture.write("two\n", to: "notes.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        let status = fixture.runner.status(of: "notes.md", in: fixture.mac)
        #expect(status.offline == ["HardBox"])
        #expect(WorkspaceSettingsForm.syncText(status) == "HardBox offline · will sync")
        #expect(fixture.read("notes.md", on: fixture.box) == "one\n")

        fixture.standIn(boxReachable: true)
        fixture.runner.reachChanged()
        #expect(await fixture.settled())
        #expect(fixture.read("notes.md", on: fixture.box) == "two\n")
        #expect(fixture.runner.status(of: "notes.md", in: fixture.mac) == SharedLineStatus())
    }

    @Test("An agent's copy inside a shared folder never travels, and stays when the folder is deleted elsewhere")
    func agentCopiesStay() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: [".claude"]))
        try fixture.write("Build it.\n", to: ".claude/skills/build/SKILL.md", on: fixture.mac)
        try fixture.write("gitdir: /elsewhere\n", to: ".claude/worktrees/agent-a1b2c3d/.git", on: fixture.mac)
        try fixture.write("the copy's\n", to: ".claude/worktrees/agent-a1b2c3d/notes.md", on: fixture.mac)
        try fixture.write("[core]\n", to: ".claude/skills/.git/config", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read(".claude/skills/build/SKILL.md", on: fixture.box) == "Build it.\n")
        #expect(fixture.read(".claude/worktrees/agent-a1b2c3d/notes.md", on: fixture.box) == nil)
        #expect(fixture.read(".claude/skills/.git/config", on: fixture.box) == nil)

        // HardBox's own copy stays when the folder goes on this Mac: only the files both shared go to the Trash.
        try fixture.write("gitdir: /there\n", to: ".claude/worktrees/agent-e4f5a6b/.git", on: fixture.box)
        try fixture.write("HardBox's copy\n", to: ".claude/worktrees/agent-e4f5a6b/work.md", on: fixture.box)
        #expect(await fixture.changed(on: fixture.box))
        try FileManager.default.removeItem(at: fixture.mac.project.root.appending(path: ".claude"))
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read(".claude/skills/build/SKILL.md", on: fixture.box) == nil)
        #expect(fixture.read(".claude/worktrees/agent-e4f5a6b/work.md", on: fixture.box) == "HardBox's copy\n")
        #expect(fixture.trashed.count == 1 && fixture.trashed.first?.hasPrefix("SKILL.md") == true)
    }

    @Test("A file git tracks never travels nor goes to the Trash: only the untracked files of a line are shared")
    func trackedFilesStay() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        try fixture.write("tracked\n", to: "docs/readme.md", on: fixture.mac)
        let bench = fixture.benches[0]
        try await bench.run(["init", "-q", "-b", "main"])
        try await bench.run(["add", "docs/readme.md"])
        try await bench.run(["-c", "user.name=Test", "-c", "user.email=test@drakkar.dev", "commit", "-q", "-m", "Docs"])
        fixture.mac.repository = .git(hasCommits: true)
        fixture.share(SharedCopyList(sync: ["docs"]))
        try fixture.write("mine\n", to: "docs/notes.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read("docs/notes.md", on: fixture.box) == "mine\n")
        #expect(fixture.read("docs/readme.md", on: fixture.box) == nil)

        // Deleted on HardBox: this Mac's untracked file goes to the Trash, its tracked one stays.
        try FileManager.default.removeItem(at: fixture.box.project.root.appending(path: "docs"))
        #expect(await fixture.changed(on: fixture.box))
        #expect(fixture.read("docs/notes.md", on: fixture.mac) == nil)
        #expect(fixture.read("docs/readme.md", on: fixture.mac) == "tracked\n")
    }

    @Test("A machine whose checkout is gone tells nothing: what the others hold stays, the line says it failed")
    func missingCheckoutDeletesNothing() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["notes.md"]))
        try fixture.write("one\n", to: "notes.md", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read("notes.md", on: fixture.box) == "one\n")

        try FileManager.default.removeItem(at: fixture.box.project.root)
        #expect(await fixture.changed(on: fixture.box))
        #expect(fixture.read("notes.md", on: fixture.mac) == "one\n")
        #expect(fixture.trashed.isEmpty)
        #expect(fixture.runner.status(of: "notes.md", in: fixture.mac).state == .failed(["HardBox"]))
    }

    @Test("A line only on one machine's own list is never compared nor sent")
    func ownLinesStayOwn() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let shown = fixture.mac.settings.snapshot()
        fixture.mac.settings.saveWorkspaceSettings(setup: nil, teardown: nil, copy: shown.copy + [".env"], shown: shown)
        try fixture.write("MAC=1\n", to: ".env", on: fixture.mac)
        #expect(await fixture.changed(on: fixture.mac))
        #expect(fixture.read(".env", on: fixture.box) == nil)
        #expect(fixture.runner.statuses[SharedFilesRunner.key(of: fixture.mac)]?.isEmpty ?? true)
    }

    @Test("Share with all machines asks which version stays when they differ, and moves at once when they match")
    func shareAsksWhenVersionsDiffer() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        for store in [fixture.mac, fixture.box] {
            let shown = store.settings.snapshot()
            store.settings.saveWorkspaceSettings(
                setup: nil,
                teardown: nil,
                copy: shown.copy + ["notes.md"],
                shown: shown
            )
        }
        try fixture.write("mac\n", to: "notes.md", on: fixture.mac)
        try fixture.write("box\n", to: "notes.md", on: fixture.box)
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        await card.firstRead()
        let row = try #require(card.form.ownRows.first { $0.title == "notes.md" })
        let question = try #require(await card.readShareQuestion(of: row))
        #expect(question.versions.map(\.name) == ["This Mac", "HardBox"])
        #expect(question.versions.map(\.machine) == ["mac", "box"])
        #expect(
            WorkspaceSettingsForm.shareQuestionTitle(row.title, machines: question.versions.map(\.name))
                == "notes.md differs on This Mac and HardBox"
        )
        #expect(WorkspaceSettingsForm.shareQuestionText(machines: 2) == "Sharing keeps one version on both machines.")
        #expect(
            WorkspaceSettingsForm.shareQuestionNote(machines: 2) == "The other one goes to the Trash on its machine."
        )
        #expect(WorkspaceSettingsForm.shareChoice(ShareVersion(machine: "mac", name: "This Mac")) == "This Mac's")

        card.share(row, keeping: question.versions[1])
        #expect(card.form.sharedRows.map(\.title) == ["notes.md"])
        #expect(!card.form.ownRows.contains { $0.title == "notes.md" })
        #expect(card.save())
        #expect(await fixture.settled())
        // HardBox's version stays on both; this Mac's goes to the Trash.
        #expect(fixture.read("notes.md", on: fixture.mac) == "box\n")
        #expect(fixture.trashed.count == 1)
        // The line left both own lists: the shared one stands in for it.
        for store in [fixture.mac, fixture.box] {
            #expect(!(store.settings.snapshot().own.copied.contains("notes.md")))
            #expect(store.settings.snapshot().shared.copy == ["notes.md"])
        }

        // The same on both: nothing to ask.
        try fixture.write("same\n", to: "todo.md", on: fixture.mac)
        try fixture.write("same\n", to: "todo.md", on: fixture.box)
        card.form.addCopy([fixture.mac.project.root.appending(path: "todo.md")])
        let same = try #require(card.form.ownRows.first { $0.title == "/todo.md" })
        #expect(await card.readShareQuestion(of: same) == nil)
        card.askToShare(same)
        #expect(await eventually { card.form.sharedRows.contains { $0.title == "/todo.md" } })
        #expect(card.pendingQuestion == nil)
    }

    @Test(
        "Keep on this machine only takes a shared line to the own list of the machine shown; the others stop copying it"
    )
    func keepOnThisMachineOnly() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["notes.md"]))
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        let row = try #require(card.form.sharedRows.first { $0.pattern == "notes.md" })
        card.form.move(row, shared: false)
        #expect(card.form.sharedRows.isEmpty)
        #expect(card.form.ownRows.contains { $0.pattern == "notes.md" })
        #expect(card.save())
        #expect(fixture.mac.settings.snapshot().own.synced == ["notes.md"])
        #expect(fixture.box.settings.snapshot().shared.isEmpty)
        #expect(!fixture.box.settings.snapshot().sync.contains("notes.md"))
    }

    @Test("On one machine the card has no groups, statuses, moves nor Send")
    func oneMachine() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.share(SharedCopyList(sync: ["notes.md"]))
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: [fixture.machines[0]])
        #expect(!card.showsMachines)
        let row = try #require(card.form.copyRows.first { $0.pattern == "notes.md" })
        #expect(card.statusText(of: row) == nil)
        #expect(card.sendChoices(of: row) == nil)
        let own = WorkspaceCopyRow(pattern: ".env", title: ".env", kind: .line)
        #expect(card.sendChoices(of: own) == nil)
    }

    @Test("What a shared line says of the machines")
    func statusWords() {
        let sides = [
            SharedFilesSide(machine: "a", name: "this Mac"), SharedFilesSide(machine: "b", name: "HardBox"),
            SharedFilesSide(machine: "c", name: "dev-1"),
        ]
        #expect(WorkspaceSettingsForm.syncText(SharedLineStatus()) == nil)
        #expect(WorkspaceSettingsForm.syncText(SharedLineStatus(state: .syncing(["HardBox"]))) == "syncing to HardBox")
        #expect(
            WorkspaceSettingsForm.syncText(SharedLineStatus(state: .syncing(["HardBox", "dev-1"])))
                == "syncing to 2 machines"
        )
        #expect(
            WorkspaceSettingsForm.syncText(SharedLineStatus(state: .conflict(Array(sides.prefix(2)))))
                == "changed on this Mac and HardBox"
        )
        #expect(
            WorkspaceSettingsForm.syncText(SharedLineStatus(state: .conflict(sides))) == "changed on 3 machines"
        )
        #expect(
            WorkspaceSettingsForm.statusHint(of: SharedLineStatus(state: .conflict(sides)))
                == "Changed on this Mac, HardBox and dev-1 since they were last the same"
        )
    }

    @Test("Choose asks with a choice per machine that changed the line, with when, and Keep grey until one is picked")
    func chooseDialog() throws {
        let changed = Date(timeIntervalSinceNow: -60)
        let versions = ["this Mac", "HardBox", "dev-1"].map { ShareVersion(machine: $0, name: $0, modified: changed) }
        let row = WorkspaceCopyRow(pattern: "docs", title: "docs/", kind: .line)
        var answers: [ShareVersion?] = []
        let dialog = ShareDialog.make(ShareQuestion(kind: .choose, row: row, versions: versions)) { answers.append($0) }
        func subtree(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + subtree($0) } }
        let texts = subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
        for text in [
            "docs/ changed on this Mac, HardBox and dev-1", "Every machine keeps one version.",
            "The others go to the Trash on their machines.",
        ] {
            #expect(texts.contains(text), "\(texts)")
        }
        let when = WorkspaceSettingsForm.changedWhen(changed)
        #expect(texts.contains("This Mac's — \(when)"), "\(texts)")
        let choices = subtree(dialog).compactMap { $0 as? ClickableSurface }.filter {
            $0.accessibilityRole() == .radioButton
        }
        #expect(choices.compactMap { $0.accessibilityLabel() } == versions.map(WorkspaceSettingsForm.shareChoice))
        let keep = try #require(subtree(dialog).compactMap { $0 as? ChromeButton }.first { $0.title == "Keep" })
        #expect(!keep.isEnabled)
        dialog.onDefault?()
        #expect(answers.isEmpty)
        choices[1].onClick?()
        #expect(keep.isEnabled)
        dialog.onDefault?()
        #expect(answers == [versions[1]])
    }

    @Test("The question of which version stays and Share parts of .claude/ go away once nothing holds them")
    func dialogsGoAway() {
        func subtree(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + subtree($0) } }
        let versions = ["this Mac", "HardBox"].map { ShareVersion(machine: $0, name: $0, modified: Date()) }
        let row = WorkspaceCopyRow(pattern: "docs", title: "docs/", kind: .line)
        let part = SharePart(
            path: ".claude/skills",
            name: "skills",
            isFolder: true,
            machines: ["HardBox"],
            isShared: false
        )
        weak var choice: NSView?
        weak var partRow: NSView?
        autoreleasepool {
            let dialog = ShareDialog.make(ShareQuestion(kind: .share, row: row, versions: versions)) { _ in }
            let clicked = subtree(dialog).compactMap { $0 as? ClickableSurface }.first {
                $0.accessibilityRole() == .radioButton
            }
            clicked?.onClick?()
            choice = clicked
            let parts = SharePartsDialog.make(
                SharePartsQuestion(folder: ClaudeAgent.settingsFolder, parts: [part], ticked: [])
            ) { _ in }
            let box = subtree(parts).compactMap { $0 as? Checkbox }.first
            _ = box?.accessibilityPerformPress()
            partRow = box?.superview
            #expect(choice != nil && partRow != nil)
        }
        #expect(choice == nil)
        #expect(partRow == nil)
    }
}

import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The page's actions on a real automation folder, with its files read.
///
/// A row picked right after an action comes before the action's first `await`: its queued work only starts once the
/// test waits.
@MainActor
private struct PageRig {
    let fixture: AutomationsFixture
    let actions: AutomationsPageActions
    let slug: String

    var state: AutomationsPageState { actions.state }
    var automations: AutomationsStore { fixture.automations }
    var app: AppStore { fixture.app }

    init() async throws {
        fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        actions = AutomationsPageActions(
            automations: fixture.automations,
            state: AutomationsPageState(),
            notices: fixture.app.noticeCenter
        )
        slug = try await fixture.automations.create(Automation(id: UUID(), name: "Logs"), prompt: "Read.").slug
        await actions.reload()
        state.select(slug: slug)
    }

    func write(_ path: String, _ text: String = "") async throws {
        try await automations.apply([.write(path: path, data: Data(text.utf8))], in: slug)
        await actions.reload()
    }

    func text(_ path: String) async -> String? {
        (try? await automations.read(path, in: slug)).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    /// Types `name` in a naming opened by `start` and presses ↵.
    func give(_ name: String, start: () -> Void) throws {
        start()
        state.typeName(name)
        actions.applyNaming(try #require(state.naming?.id))
    }

    func hasRow(_ path: String) -> Bool {
        state.files[slug]?.contains { $0.path == path } == true
    }

    /// The file `path` as its editor saves it.
    func file(_ path: String) -> AutomationEditedFile {
        AutomationEditedFile(slug: slug, path: path)
    }

    /// The file `path` on disk, written there by another program.
    func onDisk(_ path: String) throws -> URL {
        let folder = try #require(automations.entry(slug: slug)?.folder)
        return folder.appending(path: path, directoryHint: .notDirectory)
    }

    /// What the bar over the editor of `path` shows, `nil` without one.
    func conflict(_ path: String) -> ExternalChange? {
        state.conflicts[AutomationsPageState.textKey(slug, path)]
    }
}

@MainActor
@Suite("What the actions of Settings › Automations leave shown", .hangGuard)
struct AutomationsPageActionsTests {
    @Test("A new file opens, unless another row was picked while it was saved")
    func newFile() async throws {
        let rig = try await PageRig()

        try rig.give("notes.md") { rig.state.startNaming(in: rig.slug, skill: nil) }
        #expect(await eventually { rig.state.openFile == "notes.md" })
        #expect(rig.state.selection == .automation(slug: rig.slug))

        try rig.give("later.md") { rig.state.startNaming(in: rig.slug, skill: nil) }
        rig.state.select(slug: "other")
        #expect(await eventually { rig.hasRow("later.md") })
        #expect(rig.state.selection == .automation(slug: "other"))
        #expect(rig.state.openFile == nil)

        rig.state.select(slug: rig.slug)
        try rig.give("third.md") { rig.state.startNaming(in: rig.slug, skill: nil) }
        rig.state.open(file: "notes.md", in: rig.slug)
        #expect(await eventually { rig.hasRow("third.md") })
        #expect(rig.state.openFile == "notes.md")
    }

    @Test("A file renamed stays open under its new name, unless another row was picked while it moved")
    func renamedFile() async throws {
        let rig = try await PageRig()
        try await rig.write("notes.md")

        rig.state.open(file: "notes.md", in: rig.slug)
        try rig.give("renamed.md") { rig.state.startNaming(in: rig.slug, skill: nil, path: "notes.md") }
        #expect(await eventually { rig.state.openFile == "renamed.md" })

        try rig.give("again.md") { rig.state.startNaming(in: rig.slug, skill: nil, path: "renamed.md") }
        rig.state.open(file: AutomationsPage.promptFile, in: rig.slug)
        #expect(await eventually { rig.hasRow("again.md") })
        #expect(rig.state.openFile == AutomationsPage.promptFile)
    }

    @Test("A skill renamed keeps what it showed under the new name, unless another row was picked while it moved")
    func renamedSkill() async throws {
        let rig = try await PageRig()
        try await rig.write("skills/one/\(AutomationSkillFile.fileName)", AutomationSkillFile(name: "one").text)
        try await rig.write("skills/one/notes.md")

        rig.state.open(file: "notes.md", ofSkill: "one", in: rig.slug)
        rig.actions.renameSkill("one", to: "two", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "two") })
        #expect(rig.state.openFile == "notes.md")

        rig.state.select(skill: "two", in: rig.slug)
        rig.actions.renameSkill("two", to: "three", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "three") })
        #expect(rig.state.openFile == nil)

        rig.state.open(file: "notes.md", ofSkill: "three", in: rig.slug)
        rig.actions.renameSkill("three", to: "four", in: rig.slug)
        rig.state.select(slug: "other")
        #expect(await eventually { rig.hasRow("skills/four/notes.md") })
        #expect(rig.state.selection == .automation(slug: "other"))
        #expect(rig.state.openFile == nil)
    }

    @Test("A new skill and a copy of a skill show their form with their files under an expanded row")
    func newSkillExpanded() async throws {
        let rig = try await PageRig()
        let key = { (name: String) in AutomationsPageState.skillKey(rig.slug, name) }

        rig.actions.newSkill(in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "new-skill") })
        #expect(rig.state.expanded.isSuperset(of: [rig.slug, key("new-skill")]))
        #expect(rig.state.openFile == nil)
        #expect(rig.hasRow("skills/new-skill/\(AutomationSkillFile.fileName)"))

        rig.state.toggle(key("new-skill"))
        rig.actions.duplicateSkill("new-skill", in: rig.slug)
        #expect(await eventually { rig.state.selection == .skill(slug: rig.slug, name: "new-skill-copy") })
        #expect(rig.state.expanded.contains(key("new-skill-copy")))
        #expect(!rig.state.expanded.contains(key("new-skill")))
        #expect(rig.state.openFile == nil)
    }

    @Test("Text saved before a Delete comes back with Undo; a save after the file went does not bring it back")
    func saveAndDelete() async throws {
        let rig = try await PageRig()
        try await rig.write("notes.md", "on disk")

        rig.actions.saveText("typed", base: "on disk", of: rig.file("notes.md"))
        rig.actions.deleteFile("notes.md", in: rig.slug)
        #expect(await eventually { !rig.hasRow("notes.md") })

        rig.actions.saveText("late", base: "typed", of: rig.file("notes.md"))
        // The queue runs in turn: once this one is written, a write queued before it would have been too.
        rig.actions.saveText("after", base: "Read.", of: rig.file(AutomationsPage.promptFile))
        var prompt: String?
        for _ in 0..<1000 where prompt != "after" {
            prompt = await rig.text(AutomationsPage.promptFile)
        }
        #expect(prompt == "after")
        #expect(await rig.text("notes.md") == nil)

        let notice = rig.app.noticeCenter.firstNotice {
            if case .automation(.filesDeleted) = $0 { true } else { false }
        }
        guard case .automation(.filesDeleted(let deletion)) = notice?.content else {
            Issue.record("No notice of the deletion")
            return
        }
        try await rig.automations.undoDelete(deletion)
        #expect(await rig.text("notes.md") == "typed")
    }

    @Test("A save over a file changed on disk since the editor took it writes nothing, and the bar names the change")
    func saveOverChangedFile() async throws {
        let rig = try await PageRig()
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        await rig.actions.loadText(prompt, in: rig.slug)
        rig.state.note(edited: true, at: rig.file(prompt).key)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        await rig.actions.loadText(prompt, in: rig.slug)
        #expect(rig.state.texts[rig.file(prompt).key] == Data("Read.".utf8))

        rig.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })
        #expect(rig.conflict(prompt)?.kind == .changed("Theirs."))
        #expect(await rig.text(prompt) == "Theirs.")

        // While the bar stands, the editor's saves write nothing.
        rig.actions.saveText("Mine again.", base: "Mine.", of: rig.file(prompt))
        #expect(rig.conflict(prompt)?.kind == .changed("Theirs."))
        #expect(await rig.text(prompt) == "Theirs.")
    }

    @Test("Keep mine writes the editor's text over the version the bar showed, and nothing over a newer one")
    func keepMine() async throws {
        let rig = try await PageRig()
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        rig.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })

        try Data("Newer.".utf8).write(to: try rig.onDisk(prompt))
        rig.actions.keepMine("Mine.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt)?.kind == .changed("Newer.") })
        #expect(await rig.text(prompt) == "Newer.")

        rig.actions.keepMine("Mine.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) == nil })
        #expect(await rig.text(prompt) == "Mine.")
        #expect(rig.automations.entry(slug: rig.slug)?.isRunnable == false)
    }

    @Test("Take the disk version clicked while Keep mine reads the disk wins: nothing is written over it")
    func takeDuringKeepMine() async throws {
        let rig = try await PageRig()
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        rig.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })

        rig.actions.keepMine("Mine.", of: rig.file(prompt))
        // Keep mine's turn starts and waits for the disk.
        await Task.yield()
        rig.actions.takeDiskVersion(of: rig.file(prompt))
        #expect(await eventually { !rig.state.holdsText(at: rig.file(prompt).key) })
        #expect(rig.conflict(prompt) == nil)
        #expect(rig.state.texts[rig.file(prompt).key] == Data("Theirs.".utf8))
        #expect(await rig.text(prompt) == "Theirs.")
    }

    @Test("Take the disk version shows the file on disk and writes nothing")
    func takeDiskVersion() async throws {
        let rig = try await PageRig()
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        rig.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })

        rig.actions.takeDiskVersion(of: rig.file(prompt))
        #expect(rig.conflict(prompt) == nil)
        #expect(rig.state.texts[rig.file(prompt).key] == Data("Theirs.".utf8))
        #expect(!rig.state.holdsText(at: rig.file(prompt).key))
        #expect(await rig.text(prompt) == "Theirs.")
    }

    @Test("Take the disk version reads the file after the writes before it, and shows what they wrote")
    func takeAfterWrites() async throws {
        let rig = try await PageRig()
        let prompt = AutomationsPage.promptFile
        rig.state.open(file: prompt, in: rig.slug)
        try Data("Theirs.".utf8).write(to: try rig.onDisk(prompt))
        rig.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { rig.conflict(prompt) != nil })

        // A write still in turn as the bar is answered, as Keep mine's past its checks.
        let gate = Latch()
        let onDisk = try rig.onDisk(prompt)
        rig.actions.writes.perform {
            await gate.wait()
            try Data("Mine.".utf8).write(to: onDisk)
        }
        rig.actions.takeDiskVersion(of: rig.file(prompt))
        // A read that went now would find the disk as it was before the write.
        _ = await rig.text(prompt)
        gate.open()
        #expect(await eventually { rig.state.texts[rig.file(prompt).key] == Data("Mine.".utf8) })
    }

    @Test("A save of a file unchanged on disk writes it, and the automation stays allowed")
    func saveKeepsAllow() async throws {
        let rig = try await PageRig()
        let prompt = AutomationsPage.promptFile
        #expect(rig.automations.entry(slug: rig.slug)?.isRunnable == true)

        rig.actions.saveText("Mine.", base: "Read.", of: rig.file(prompt))
        #expect(await eventually { await rig.text(prompt) == "Mine." })
        #expect(rig.conflict(prompt) == nil)
        #expect(await eventually { rig.automations.entry(slug: rig.slug)?.isRunnable == true })
    }

    @Test("An open file deleted on disk under typed text stays open with the bar; Close lets it go unwritten")
    func deletedUnderTypedText() async throws {
        let rig = try await PageRig()
        try await rig.write("notes.md", "on disk")
        rig.state.open(file: "notes.md", in: rig.slug)
        rig.state.note(edited: true, at: rig.file("notes.md").key)

        try FileManager.default.removeItem(at: try rig.onDisk("notes.md"))
        await rig.automations.refresh()
        await rig.actions.reload()
        #expect(!rig.hasRow("notes.md"))
        #expect(rig.state.openFile == "notes.md")
        #expect(rig.conflict("notes.md")?.kind == .deleted)

        rig.actions.closeConflicted(rig.file("notes.md"))
        #expect(rig.state.openFile == nil)
        #expect(rig.conflict("notes.md") == nil)
        #expect(await rig.text("notes.md") == nil)
    }

    @Test("An open file deleted on disk with nothing typed closes as before")
    func deletedWithoutTypedText() async throws {
        let rig = try await PageRig()
        try await rig.write("notes.md", "on disk")
        rig.state.open(file: "notes.md", in: rig.slug)

        try FileManager.default.removeItem(at: try rig.onDisk("notes.md"))
        await rig.automations.refresh()
        await rig.actions.reload()
        #expect(rig.state.openFile == nil)
        #expect(rig.conflict("notes.md") == nil)
    }

    @Test("Stop all that fails says why in the panel's head")
    func stopAllFailureShows() async throws {
        let state = AutomationsPageState()
        await AutomationsPageActions.stopAll(of: Harness().store.automations, telling: state)
        #expect(state.problem == AutomationActionError.noSuchAutomation.description)
    }
}

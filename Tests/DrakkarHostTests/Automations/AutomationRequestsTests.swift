import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Agents' requests about automations", .hangGuard)
struct AutomationRequestsTests {
    private static let asker = FileAutomationStore.Asker(
        author: AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: Date(timeIntervalSince1970: 1e9)),
        agentID: "pane-1"
    )

    private let machineParts: AutomationRunnerParts
    private let temp: TempFolder
    private let trash: URL

    init() throws {
        temp = try TempFolder()
        trash = try temp.folder("trash")
        machineParts = AutomationMoveTests.Machine.parts(folder: try temp.folder("support"), trash: trash)
    }

    private var store: FileAutomationStore { machineParts.store() }

    private func prompt(of slug: String) throws -> String {
        let file = machineParts.places.automation(slug).appending(path: Automation.promptFileName)
        return try String(contentsOf: file, encoding: .utf8)
    }

    private func write(_ text: String, to path: String) -> AutomationFolderEdit {
        .write(path: path, data: Data(text.utf8))
    }

    private func working() async throws -> (AutomationEntry, Automation) {
        let entry = try await store.create(
            Automation(id: UUID(), name: "Morning logs", tools: ["logs.read"]),
            prompt: "Read the logs.\nBe short."
        )
        try await store.setEnabled(true, for: try #require(entry.automation?.id))
        return (entry, try #require(entry.automation))
    }

    @Test("A change waits apart from the folder, which goes on allowed; Allow makes it and keeps the permission")
    func changeWaits() async throws {
        let (was, automation) = try await working()
        var wanted = automation
        wanted.model = "opus"
        wanted.tools = ["logs.read", "chat.send"]
        let files = [write("Read the logs.\nBe brief.", to: "PROMPT.md"), write("echo hi", to: "run.sh")]
        let entry = try await store.ask(was.slug, settings: wanted, files: files, by: Self.asker)

        #expect(entry.isRunnable && entry.isEnabled && entry.hash == was.hash && entry.automation == automation)
        #expect(try prompt(of: was.slug) == "Read the logs.\nBe short.")
        guard case .ready = await store.check(automation.id, inFolder: was.slug) else {
            Issue.record("The version allowed does not run")
            return
        }
        let asked = try #require(entry.asked)
        #expect(asked.author == Self.asker.author && asked.agentID == "pane-1" && !asked.isNew)
        #expect(asked.automation == wanted && asked.problem == nil)
        #expect(asked.request.changes.map(\.path) == ["PROMPT.md", "automation.json", "run.sh"])
        #expect(asked.request.runs.filter(\.isNew).map(\.item.value) == ["chat.send", "run.sh"])
        let texts = asked.texts.map { [$0.path, $0.added.joined(), $0.removed.joined()] }
        #expect(texts == [["PROMPT.md", "Be brief.", "Be short."], ["run.sh", "echo hi", ""]])

        let after = try await store.allowRequest(asked.id, in: was.slug, shown: try #require(was.hash))
        #expect(after.isRunnable && after.asked == nil && after.automation == wanted && after.isEnabled)
        #expect(after.hash == asked.request.hash)
        #expect(try prompt(of: was.slug) == "Read the logs.\nBe brief.")
    }

    @Test("A second change adds to the first and takes its place, also after a restart; the first is allowed no more")
    func secondChange() async throws {
        let (was, automation) = try await working()
        var wanted = automation
        wanted.model = "opus"
        let first = try await store.ask(
            was.slug,
            settings: wanted,
            files: [write("New.", to: "PROMPT.md")],
            by: Self.asker
        )
        let old = try #require(first.asked)
        wanted.tasksAtOnce = 5
        let second = try await store.ask(was.slug, settings: wanted, files: [write("x", to: "a.txt")], by: Self.asker)
        let asked = try #require(second.asked)
        #expect(asked.id != old.id && asked.automation.model == "opus" && asked.automation.tasksAtOnce == 5)
        #expect(asked.request.changes.map(\.path) == ["PROMPT.md", "a.txt", "automation.json"])
        let same = try await store.ask(was.slug, settings: wanted, files: [], by: Self.asker)
        #expect(same.asked == asked)

        let hash = try #require(was.hash)
        await #expect(throws: AutomationStoreError.changedSince(slug: was.slug)) {
            _ = try await store.allowRequest(old.id, in: was.slug, shown: hash)
        }
        await #expect(throws: AutomationStoreError.changedSince(slug: was.slug)) {
            _ = try await store.declineRequest(old.id, in: was.slug)
        }
        let back = try await store.ask(
            was.slug,
            settings: automation,
            files: [write("Read the logs.\nBe short.", to: "PROMPT.md"), .delete(path: "a.txt")],
            by: Self.asker
        )
        #expect(back.asked == nil && machineParts.places.changeRequests.read().bySubject.isEmpty)
    }

    @Test("An Allow over a folder the user edited since is refused; shown again, it keeps what the user changed")
    func userEditsMeanwhile() async throws {
        let (was, automation) = try await working()
        var wanted = automation
        wanted.model = "opus"
        let shown = try await store.ask(
            was.slug,
            settings: wanted,
            files: [write("New.", to: "PROMPT.md")],
            by: Self.asker
        )
        let asked = try #require(shown.asked)
        var mine = automation
        mine.name = "Evening logs"
        let edited = try await store.edit(was.slug, shown: was.hash, edits: [.settings(mine)])
        #expect(edited.isRunnable && edited.asked?.id == asked.id)
        await #expect(throws: AutomationStoreError.changedSince(slug: was.slug)) {
            _ = try await store.allowRequest(asked.id, in: was.slug, shown: was.hash ?? "")
        }
        let after = try await store.allowRequest(asked.id, in: was.slug, shown: edited.hash ?? "")
        #expect(after.automation?.name == "Evening logs" && after.automation?.model == "opus" && after.isRunnable)
    }

    @Test("A folder changed by hand still waits after the Allow of an agent's change over it")
    func handEditStaysWaiting() async throws {
        let (was, automation) = try await working()
        let file = machineParts.places.automation(was.slug).appending(path: "by-hand.sh")
        try Data("echo".utf8).write(to: file)
        let shown = try await store.ask(
            was.slug,
            settings: automation,
            files: [write("New.", to: "PROMPT.md")],
            by: Self.asker
        )
        #expect(shown.allowRequest != nil && shown.asked != nil && shown.news.count == 2)
        let after = try await store.allowRequest(try #require(shown.asked).id, in: was.slug, shown: shown.hash ?? "")
        #expect(after.allowRequest != nil && after.asked == nil)
    }

    @Test("Decline leaves the folder as it is; deleting a file that is not there is refused")
    func decline() async throws {
        let (was, automation) = try await working()
        let shown = try await store.ask(
            was.slug,
            settings: automation,
            files: [write("New.", to: "PROMPT.md")],
            by: Self.asker
        )
        #expect(try await store.declineRequest(try #require(shown.asked).id, in: was.slug) == nil)
        let after = await store.list().first
        #expect(after?.asked == nil && after?.hash == was.hash && after?.isRunnable == true)
        await #expect(throws: AutomationStoreError.refused(reason: "There is no gone.txt to delete.")) {
            _ = try await store.ask(was.slug, settings: automation, files: [.delete(path: "gone.txt")], by: Self.asker)
        }
        var broken = automation
        broken.runFirst = "missing.sh"
        let asked = try await store.ask(was.slug, settings: broken, files: [], by: Self.asker).asked
        #expect(asked?.problem == "Run first: missing.sh is missing.")
    }

    @Test("Decline of a change of an automation made by hand and never allowed leaves it as the user made it")
    func declineOverHandMade() async throws {
        let automation = Automation(id: UUID(), name: "Mine")
        let folder = machineParts.places.automation("mine")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try automation.encoded().write(to: folder.appending(path: Automation.fileName))
        try Data("My prompt.".utf8).write(to: folder.appending(path: Automation.promptFileName))
        let was = try #require(await store.list().first)
        #expect(was.allowRequest != nil)

        let change = [write("Another.", to: "PROMPT.md")]
        let shown = try await store.ask("mine", settings: automation, files: change, by: Self.asker)
        let asked = try #require(shown.asked)
        #expect(!asked.isNew && shown.hash == was.hash)
        #expect(try prompt(of: "mine") == "My prompt.")
        #expect(try await store.declineRequest(asked.id, in: "mine") == nil)
        #expect(await store.list() == [was])
        #expect(try prompt(of: "mine") == "My prompt.")

        let again = try #require(
            try await store.ask("mine", settings: automation, files: change, by: Self.asker).asked
        )
        let after = try await store.allowRequest(again.id, in: "mine", shown: try #require(was.hash))
        #expect(try prompt(of: "mine") == "Another.")
        #expect(after.allowRequest != nil && after.asked == nil)
    }

    @Test("A new automation waits in its folder, whole; a second save goes on with it; Decline trashes it, with Undo")
    func newAutomation() async throws {
        let automation = Automation(id: UUID(), name: "Nightly")
        let made = try await store.ask(automation, prompt: "Go.", files: [write("echo", to: "a.sh")], by: Self.asker)
        #expect(made.allowRequest != nil && made.asked?.isNew == true && made.news.count == 1)
        #expect(made.asked?.request.runs.map(\.item.value) == ["a.sh"])
        let again = try await store.ask(
            made.slug,
            settings: automation,
            files: [write("Go on.", to: "PROMPT.md")],
            by: Self.asker
        )
        #expect(try prompt(of: made.slug) == "Go on.")
        let asked = try #require(again.asked)
        #expect(asked.isNew && asked.id != made.asked?.id && asked.request.hash == again.hash)

        let deletion = try #require(try await store.declineRequest(asked.id, in: made.slug))
        #expect(await store.list().isEmpty && machineParts.places.changeRequests.read().bySubject.isEmpty)
        try await store.restore(deletion)
        #expect(await store.list().first?.asked?.id == asked.id)

        let allowed = try await store.allowRequest(asked.id, in: made.slug, shown: again.hash ?? "")
        #expect(allowed.isRunnable && allowed.asked == nil)
        #expect(machineParts.places.changeRequests.read().bySubject.isEmpty)
    }

    @Test("A new automation changed by hand since the agent saved it is a change like any other: no agent's request")
    func newAutomationEditedByHand() async throws {
        let made = try await store.ask(
            Automation(id: UUID(), name: "Nightly"),
            prompt: "Go.",
            files: [],
            by: Self.asker
        )
        let file = machineParts.places.automation(made.slug).appending(path: Automation.promptFileName)
        try Data("Other.".utf8).write(to: file)
        let entry = await store.list().first
        #expect(entry?.allowRequest != nil && entry?.asked == nil)

        let automation = try #require(entry?.automation)
        let later = [write("Agent's.", to: "PROMPT.md")]
        let asked = try #require(
            try await store.ask(made.slug, settings: automation, files: later, by: Self.asker).asked
        )
        #expect(!asked.isNew)
        #expect(try await store.declineRequest(asked.id, in: made.slug) == nil)
        #expect(try prompt(of: made.slug) == "Other.")
    }

    @Test("A renamed connection's tools take the new name in what waits, under the same request")
    func followsRenames() async throws {
        let (was, automation) = try await working()
        var wanted = automation
        wanted.tools = ["logs.read", "chat.send", "secret(KEY)"]
        let asked = try #require(try await store.ask(was.slug, settings: wanted, files: [], by: Self.asker).asked)
        let renames = [ConnectionRename(from: "chat", to: "team.chat"), ConnectionRename(from: "KEY", to: "team.KEY")]
        try await store.followRenames(renames, in: was.slug)
        let after = await store.list().first?.asked
        #expect(after?.id == asked.id)
        #expect(after?.automation.tools == ["logs.read", "team.chat.send", "secret(team.KEY)"])
    }

    @Test("A move takes what waits along: a change of a working automation, and one that never ran")
    func moves() async throws {
        let there = try await AutomationMoveTests.Machine.start()
        let (was, automation) = try await working()
        let change = [write("New.", to: "PROMPT.md")]
        let asked = try #require(
            try await store.ask(was.slug, settings: automation, files: change, by: Self.asker).asked
        )
        let new = try await store.ask(Automation(id: UUID(), name: "Nightly"), prompt: "Go.", files: [], by: Self.asker)
        for slug in [was.slug, new.slug] {
            let export = AutomationExport(package: try await store.export(slug))
            _ = try await there.automations.import(export.package)
            let deletion = try await store.deleteMoved(slug, exported: export.key, log: DrakkarLog.silent)
            #expect(deletion.request == nil)
        }
        #expect(machineParts.places.changeRequests.read().bySubject.isEmpty)
        let moved = await there.entry(was.slug)
        #expect(moved?.isRunnable == true && moved?.asked?.id == asked.id && moved?.asked?.agentID == nil)
        let added = await there.entry(new.slug)
        #expect(added?.asked?.isNew == true && added?.asked?.author == Self.asker.author)
        await there.client.disconnect()
    }

    @Test("The clients are told of an agent's save that changes no folder, as a server's window learns of it")
    func savedChangeIsTold() async throws {
        let there = try await AutomationMoveTests.Machine.start()
        let project = try there.temp.folder("shop").path(percentEncoded: false)
        let automation = Automation(id: UUID(), name: "Nightly", projectPath: PathKey.normalized(project))
        let works = try await there.automations.create(automation, prompt: "Go.")
        let place = AgentWorkspace(project: project, folder: project, projectName: "Shop")
        _ = try await there.client.call(.agentPlace, AgentPlacement(agentID: "pane-1", workspace: place))
        var deliveries = await there.client.events([.automations]).makeAsyncIterator()
        _ = try await deliveries.next()

        let facts = AutomationToolFacts(projects: [], takenNames: [], place: "shop · main")
        let answer = try await there.client.agentTool(
            AgentToolParams(
                agentID: "pane-1",
                tool: AutomationMCPTools.automationSave,
                arguments: ["automation": "Nightly", "prompt": "Go on."],
                context: .pane(.automation(facts))
            )
        )
        #expect(!answer.isError, "\(answer.text)")
        guard case .event(let event)? = try await deliveries.next() else {
            Issue.record("Nothing was told")
            return
        }
        #expect(event.body == .folderChanged(on: .automations))
        let entry = try #require(await there.entry(works.slug))
        #expect(entry.hash == works.hash && entry.asked?.author.place == "shop · main")
        #expect(entry.asked?.agentID == "pane-1")
        await there.client.disconnect()
    }

    @Test("A delete takes what waits with the folder, and its Undo brings it back")
    func deleteAndRestore() async throws {
        let (was, automation) = try await working()
        let asked = try await store.ask(
            was.slug,
            settings: automation,
            files: [write("New.", to: "PROMPT.md")],
            by: Self.asker
        ).asked
        let deletion = try await store.delete(was.slug)
        #expect(machineParts.places.changeRequests.read().bySubject.isEmpty)
        try await store.restore(deletion)
        let back = await store.list().first
        #expect(back?.isRunnable == true && back?.asked == asked)
    }
}

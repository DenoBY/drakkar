import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("What Settings › Automations writes in an automation's folder", .hangGuard)
struct AutomationFolderEditsTests {
    /// The automations of `fixture` with the files of their folders as read now.
    private static func edits(_ fixture: AutomationsFixture, rows: [String: [AutomationFileRow]] = [:])
        -> AutomationFolderEdits
    {
        AutomationFolderEdits(automations: fixture.automations) { rows[$0] ?? [] }
    }

    private static func text(_ path: String, in slug: String, of fixture: AutomationsFixture) async -> String? {
        guard let data = try? await fixture.automations.read(path, in: slug) else { return nil }
        return String(bytes: data, encoding: .utf8)
    }

    @Test("+ Add makes an automation that runs only with Run now, with the prompt that asks what to do")
    func create() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)

        let entry = try await Self.edits(fixture).create(on: nil)
        #expect(entry.automation?.schedule == .manual)
        #expect(entry.automation?.model == "sonnet")
        #expect(await Self.text("PROMPT.md", in: entry.slug, of: fixture) == "What should the agent do on each run?")
    }

    @Test("+ Add takes the main agent, and on a server the one that runs there")
    func createWithMainAgent() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        var settings = fixture.app.settings
        settings.chosenMainAgent = .codex
        await fixture.app.appSettings.save(settings)
        let server = HostID(rawValue: "server")
        #expect(fixture.automations.agentOfNew(on: server) == .codex)
        var saved = SavedServer(name: "dev-1", address: "dev@dev-1")
        saved.hostId = server.rawValue
        saved[.claude] = SavedServerAgent(signInMethod: .token)
        fixture.app.machines.add(saved, link: ReplicaMachine.Link(client: fixture.app.machines.thisMac.client))
        #expect(fixture.automations.agentOfNew(on: server) == .claude)
        #expect(fixture.app.agentChoices(for: .ask, onServerNamed: "dev-1") == [.claude])
        fixture.app.machines.update("dev-1") { $0[.codex] = SavedServerAgent(signInMethod: .account) }
        #expect(fixture.automations.agentOfNew(on: server) == .codex)
        let entry = try await Self.edits(fixture).create(on: nil)
        #expect(entry.automation?.agent == .codex)
        #expect(entry.automation?.model == nil)
    }

    @Test("A file moved takes Run first with it, and keeps its executable bit; one deleted leaves Run after empty")
    func moveAndDelete() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let slug = entry.slug
        var automation = try #require(entry.automation)
        automation.runFirst = "setup.sh"
        automation.runAfter = "report.sh"
        try await fixture.automations.apply(
            [
                .write(path: "setup.sh", data: Data("echo".utf8), executable: true),
                .write(path: "report.sh", data: Data("echo".utf8)),
                .settings(automation),
            ],
            in: slug
        )
        let rows = try await fixture.automations.files(of: slug)
        let edits = Self.edits(fixture, rows: [slug: rows])

        try await edits.move("setup.sh", to: "scripts/setup.sh", in: slug)
        let moved = try await fixture.automations.files(of: slug)
        #expect(moved.first { $0.path == "scripts/setup.sh" }?.isExecutable == true)
        #expect(!moved.contains { $0.path == "setup.sh" })
        #expect(fixture.automations.entry(slug: slug)?.automation?.runFirst == "scripts/setup.sh")

        try await edits.deleteFile("report.sh", in: slug)
        #expect(try await !fixture.automations.files(of: slug).contains { $0.path == "report.sh" })
        #expect(fixture.automations.entry(slug: slug)?.automation?.runAfter == nil)
        #expect(fixture.automations.entry(slug: slug)?.automation?.runFirst == "scripts/setup.sh")
    }

    @Test("A skill renamed moves its folder, names itself anew in SKILL.md, and Run first follows its script")
    func renameSkill() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let slug = entry.slug
        let edits = Self.edits(fixture)
        try await edits.newSkill("lint", in: slug)
        var automation = try #require(fixture.automations.entry(slug: slug)?.automation)
        automation.runFirst = "skills/lint/run.sh"
        try await fixture.automations.apply(
            [.write(path: "skills/lint/run.sh", data: Data("echo".utf8)), .settings(automation)],
            in: slug
        )
        let rows = try await fixture.automations.files(of: slug)

        try await Self.edits(fixture, rows: [slug: rows]).renameSkill("lint", to: "check", in: slug)
        let paths = try await fixture.automations.files(of: slug).map(\.path)
        #expect(paths.contains("skills/check/SKILL.md") && paths.contains("skills/check/run.sh"))
        #expect(!paths.contains { $0.hasPrefix("skills/lint") })
        let skill = AutomationSkillFile(text: await Self.text("skills/check/SKILL.md", in: slug, of: fixture) ?? "")
        #expect(skill["name"] == "check")
        #expect(fixture.automations.entry(slug: slug)?.automation?.runFirst == "skills/check/run.sh")
    }

    @Test("A SKILL.md's editor writes its text under the header on disk, and shows the file without it")
    func skillFile() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let slug = entry.slug
        let edits = Self.edits(fixture)
        try await edits.newSkill("lint", in: slug)
        let file = AutomationEditedFile(slug: slug, path: "skills/lint/SKILL.md", skill: "lint")
        var kept: [Data] = []

        try await edits.write("Run the linter.", of: file) { kept.append($0) }
        let whole = try #require(await Self.text(file.path, in: slug, of: fixture))
        #expect(kept == [Data(whole.utf8)])
        #expect(AutomationSkillFile(text: whole)["name"] == "lint")
        #expect(await edits.diskVersion(of: file).kind == .changed("Run the linter."))
        let shown = AutomationFolderEdits.shownData("Other.", of: file, lastRead: Data(whole.utf8))
        let shownSkill = AutomationSkillFile(text: String(bytes: shown, encoding: .utf8) ?? "")
        #expect(shownSkill["name"] == "lint" && shownSkill.body == "Other.")

        try await edits.deleteSkill("lint", in: slug)
        #expect(await edits.diskVersion(of: file).kind == .deleted)
    }
}

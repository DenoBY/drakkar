import AppKit
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Workspace settings: an agent asks every machine to keep a line the same", .hangGuard)
struct SharedAskTests {
    /// sundial on this Mac and on HardBox, each a checkout of its own on this Mac with the same app; the agent works in
    /// this Mac's checkout, whose `.claude/skills/` HardBox lacks.
    private struct Fixture {
        let benches: [BenchProject]
        let app: AppStore
        let tools: DrakkarTools
        /// The pane of the calling agent.
        let agent: String

        var mac: ProjectStore { benches[0].store }
        var box: ProjectStore { benches[1].store }
        var runner: SharedFilesRunner { app.sharedFiles }
        var preferences: ProjectPreferences { app.preferences.preferences(for: mac.project.root) }

        var machines: [WorkspaceSettingsMachine] {
            [
                WorkspaceSettingsMachine(name: "This Mac", isThisMac: true, store: mac),
                WorkspaceSettingsMachine(name: "HardBox", isThisMac: false, store: box),
            ]
        }

        func save(_ arguments: [String: JSONValue]) async -> MCPToolResult {
            await tools.call(
                tool: WorkspaceSettingsMCPTools.saveWorkspaceSettings,
                arguments: arguments,
                agentID: agent
            )
        }

        func read() async throws -> [String: JSONValue] {
            let result = await tools.call(
                tool: WorkspaceSettingsMCPTools.workspaceSettings,
                arguments: [:],
                agentID: agent
            )
            return try #require(try SharedAskTests.json(result)["settings"]?.objectValue)
        }

        /// The notices of agents' saves of the workspace settings, oldest first.
        var notices: [WorkspaceNotice] {
            app.noticeCenter.stacks.values.flatMap { stack in
                stack.compactMap { notice in
                    if case .workspace(let shown) = notice.content { shown } else { nil }
                }
            }
        }

        func exists(_ path: String, on store: ProjectStore) -> Bool {
            FileManager.default.fileExists(atPath: store.project.root.appending(path: path).path(percentEncoded: false))
        }

        /// Waits until no pass of the runner waits or runs.
        func settled() async -> Bool {
            await eventually { runner.isIdle }
        }

        func remove() {
            benches.forEach { $0.remove() }
        }
    }

    fileprivate static func json(_ result: MCPToolResult) throws -> [String: JSONValue] {
        try #require(try JSONDecoder().decode(JSONValue.self, from: Data(result.text.utf8)).objectValue)
    }

    private static let skills: JSONValue = ["path": ".claude/skills/", "mode": "sync"]
    private static let skill = ".claude/skills/build/SKILL.md"

    private func fixture(machines: Int = 2) throws -> Fixture {
        let thisMac = LocalHost.inProcess(trash: { _ in })
        Task { _ = try? await thisMac.client.connect(over: await thisMac.connect()) }
        let benches = try BenchProject.sharingApp(["sundial", "sundial"]) { services in
            var services = services
            // This Mac's host keeps the preferences, as the app's does: it reads them for workspace_settings.
            services.preferences = HostProjectPreferences(client: thisMac.client, delay: .zero)
            return AppStore(services: services, thisMac: thisMac, commandShortcut: Keymap.keys(ofNamed:in:))
        }
        let app = try #require(benches[0].app)
        let window = WindowModel()
        window.projects = [benches[0].store]
        app.appWindows.windows = [window]
        app.sharedFiles.debounce = .milliseconds(10)
        if machines > 1 {
            app.sharedFiles.standIns[SharedFilesRunner.key(of: benches[0].store)] = [
                SharedFilesMachine(id: "mac", name: "This Mac", isThisMac: true, store: benches[0].store),
                SharedFilesMachine(id: "box", name: "HardBox", isThisMac: false, store: benches[1].store),
            ]
        }
        let file = benches[0].root.appending(path: Self.skill)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Build it.\n".utf8).write(to: file)
        let pane = try #require(benches[0].store.tabState.newTab(.claude).orderedPanes.first)
        return Fixture(benches: benches, app: app, tools: DrakkarTools(app: app), agent: pane.agentID)
    }

    @Test("The line asked for waits for Allow: not shared, nothing synced; the card shows it under On every machine")
    func waitsForAllow() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let result = await fixture.save(["shared": [Self.skills]])
        #expect(!result.isError, "\(result.text)")
        let answer = try Self.json(result)
        #expect(answer["note"]?.stringValue?.hasSuffix(WorkspaceSettingsWords.sharedSavedNote) == true)
        #expect(
            answer["waiting"]
                == [
                    [
                        "path": ".claude/skills", "mode": "sync", "shared": true,
                        "reason": .string(WorkspaceSettingsWords.sharedWaitingReason),
                    ]
                ]
        )
        let settings = fixture.mac.settings.snapshot()
        #expect(!settings.shared.contains(".claude/skills"))
        #expect(settings.pendingShared.rows == [CopyRow(path: ".claude/skills", mode: .sync)])
        #expect(fixture.notices.count == 1)

        fixture.runner.filesChanged(in: fixture.mac)
        #expect(await fixture.settled())
        #expect(!fixture.exists(Self.skill, on: fixture.box))

        let read = try await fixture.read()
        #expect(read["machines"] == ["This Mac", "HardBox"])
        #expect(
            read["waiting_for_allow"]?.objectValue?["shared"] == [["path": ".claude/skills", "mode": "sync"]]
        )

        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        await card.firstRead()
        let row = try #require(card.form.sharedRows.first { $0.isAsked })
        #expect(row.title == ".claude/skills/" && row.mode == .sync && row.awaitsAllow)
        #expect(!card.form.canEdit(row) && !card.form.canMove(row))
        #expect(WorkspaceSettingsForm.askedWarning == "Waits for you: the agent asks to share it")
    }

    @Test("Allow makes the line shared, out of the request, and its files reach the other machine")
    func allowShares() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        _ = await fixture.save(["shared": [Self.skills]])
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        await card.firstRead()
        let row = try #require(card.form.sharedRows.first { $0.isAsked })
        card.form.allowShared(row)

        let settings = fixture.mac.settings.snapshot()
        #expect(settings.shared.sync == [".claude/skills"])
        #expect(settings.pendingShared.isEmpty && fixture.preferences.pendingSharedList == nil)
        #expect(await eventually { fixture.exists(Self.skill, on: fixture.box) })
        #expect(await fixture.settled())
        card.form.diskChanged()
        #expect(card.form.sharedRows.map(\.title) == [".claude/skills/"])
        #expect(card.form.sharedRows.allSatisfy { !$0.isAsked })
    }

    @Test("Allow while the shared lines are edited on the card keeps the line through Done")
    func allowWithEdits() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        _ = await fixture.save(["shared": [Self.skills]])
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        await card.firstRead()
        card.form.addCopy([fixture.mac.project.root.appending(path: "notes.md")], shared: true)
        let row = try #require(card.form.sharedRows.first { $0.isAsked })
        card.form.allowShared(row)
        #expect(card.save())
        #expect(Set(fixture.mac.settings.snapshot().shared.rows.map(\.path)) == [".claude/skills", "/notes.md"])
    }

    @Test("× drops the request: nothing is shared")
    func dismiss() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        _ = await fixture.save(["shared": [Self.skills]])
        let card = WorkspaceSettingsMachines(project: fixture.mac, machines: fixture.machines)
        await card.firstRead()
        let row = try #require(card.form.sharedRows.first { $0.isAsked })
        card.form.dismissShared(row)
        #expect(fixture.preferences.pendingSharedList == nil)
        #expect(fixture.mac.settings.snapshot().shared.isEmpty)
    }

    @Test("What each machine keeps its own, a pattern, and a project on one machine are refused; nothing is saved")
    func refusals() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let refused: [(JSONValue, String)] = [
            (".claude/settings.local.json", ".claude/settings.local.json is each machine's own"),
            (
                ["path": ".claude/", "mode": "sync"],
                ".claude/ whole holds each machine's own settings and agent copies"
            ),
            (".claude/worktrees/agent-a1b2c3d/notes.md", ".claude/worktrees is each machine's own"),
            ("vendor/.git/config", "git's own folder is each machine's own"),
            (".claude/skills/*", "is a pattern"),
        ]
        for (entry, reason) in refused {
            let result = await fixture.save(["shared": [entry], "setup": "npm ci"])
            #expect(result.isError && result.text.hasPrefix("Nothing was saved: "), "\(result.text)")
            #expect(result.text.contains(reason), "\(result.text)")
        }
        #expect(fixture.preferences.pendingSharedList == nil && fixture.preferences.pendingCommands == nil)

        let alone = try self.fixture(machines: 1)
        defer { alone.remove() }
        let result = await alone.save(["shared": [Self.skills]])
        #expect(result.isError && result.text == WorkspaceSettingsWords.sharedOnOneMachine("sundial"))
        #expect(alone.preferences.pendingSharedList == nil)
        #expect(try await alone.read()["machines"] == nil)
    }

    @Test("The agent cannot take a shared line back: left out of copy and shared, it stays; asked again, it is named")
    func cannotRemove() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        fixture.mac.settings.saveSharedCopyList(SharedCopyList(sync: [".claude/skills"]))
        let result = await fixture.save(["copy": [".env"], "shared": [Self.skills]])
        #expect(!result.isError, "\(result.text)")
        #expect(try Self.json(result)["already_shared"] == [".claude/skills"])
        #expect(fixture.mac.settings.snapshot().shared.sync == [".claude/skills"])
        #expect(fixture.preferences.pendingSharedList == nil)
    }

    @Test("Undo takes the request back")
    func undo() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        _ = await fixture.save(["shared": [Self.skills]])
        let notice = try #require(fixture.notices.first)
        await fixture.app.appNotices.undoWorkspaceSettings(notice)
        #expect(fixture.preferences.pendingSharedList == nil)
        #expect(fixture.mac.settings.snapshot().shared.isEmpty)
    }

    @Test("A save that asks nothing to be shared leaves the asks as the user left them")
    func saveWithoutAskKeepsUsersChoice() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        _ = await fixture.save(["shared": [Self.skills]])
        fixture.mac.settings.dismissSharedLine(CopyRow(path: ".claude/skills", mode: .sync))
        let result = await fixture.save(["setup": "npm ci"])
        #expect(!result.isError, "\(result.text)")
        #expect(fixture.preferences.pendingSharedList == nil)
    }

    @Test("Undo after Allow of one ask takes back only the others; the allowed line stays shared")
    func undoAfterAllow() async throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        _ = await fixture.save(["shared": [Self.skills, "notes.md"]])
        fixture.mac.settings.allowSharedLine(CopyRow(path: ".claude/skills", mode: .sync))
        let notice = try #require(fixture.notices.first)
        await fixture.app.appNotices.undoWorkspaceSettings(notice)
        #expect(fixture.preferences.pendingSharedList == nil)
        #expect(fixture.mac.settings.snapshot().shared.sync == [".claude/skills"])
    }
}

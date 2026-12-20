import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@Suite("The automations store", .serialized)
@MainActor
struct AutomationsStoreTests {
    @Test("Allow block: a file changed outside shows what waits; nothing runs until the shown version is allowed")
    func allowBlock() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        #expect(fixture.automations.entry(slug: entry.slug)?.isRunnable == true)

        try fixture.changeFromOutside(entry)
        await fixture.automations.refresh()
        let waiting = try #require(fixture.automations.entry(slug: entry.slug))
        let request = try #require(waiting.allowRequest)
        #expect(request.changes == [AutomationFileChange(path: "PROMPT.md", kind: .changed)])
        #expect(fixture.automations.canRunNow(waiting) == false)

        await #expect(throws: AutomationActionError.waitsForAllow(name: "Morning logs")) {
            try await fixture.automations.runNow(id)
        }
        #expect(fixture.requests.pending().isEmpty)
        #expect(fixture.processes.requests.isEmpty)

        // What was shown is not what is on disk any more.
        try fixture.changeFromOutside(entry, text: "Delete everything.")
        await #expect(throws: AutomationActionError.self) {
            try await fixture.automations.allow(entry.slug, shown: request.hash)
        }
        #expect(fixture.automations.entry(slug: entry.slug)?.allowRequest != nil)

        let again = try #require(fixture.automations.entry(slug: entry.slug)?.allowRequest)
        try await fixture.automations.allow(entry.slug, shown: again.hash)
        let allowed = try #require(fixture.automations.entry(slug: entry.slug))
        #expect(allowed.isRunnable)
        #expect(fixture.automations.canRunNow(allowed))
        try await fixture.automations.runNow(id)
        #expect(
            fixture.requests.pending().contains { $0.action == .runNow(automationID: id) }
        )
    }

    @Test("The tick is inactive while the automation waits, whatever it was, and comes back as it was after Allow")
    func disabledTick() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        try await fixture.automations.setEnabled(true, slug: entry.slug)
        #expect(fixture.automations.entry(slug: entry.slug)?.tick == .on)

        try fixture.changeFromOutside(entry)
        await fixture.automations.refresh()
        #expect(fixture.automations.entry(slug: entry.slug)?.tick == .waiting(wasOn: true))
        await #expect(throws: AutomationActionError.waitsForAllow(name: "Morning logs")) {
            try await fixture.automations.setEnabled(false, slug: entry.slug)
        }
        #expect(fixture.automations.entry(slug: entry.slug)?.isEnabled == true)

        let request = try #require(fixture.automations.entry(slug: entry.slug)?.allowRequest)
        try await fixture.automations.allow(entry.slug, shown: request.hash)
        #expect(fixture.automations.entry(slug: entry.slug)?.tick == .on)
        try await fixture.automations.setEnabled(false, slug: entry.slug)
        #expect(fixture.automations.entry(slug: entry.slug)?.tick == .off)
    }

    @Test("A form's edit keeps the permission when the disk was what it showed, and not when it wasn't")
    func formEdit() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let edit = AutomationFolderEdit.write(path: "PROMPT.md", data: Data("New".utf8))
        let saved = try await fixture.automations.edit(entry.slug, shown: entry.hash, edits: [edit])
        #expect(saved.isRunnable)

        try fixture.changeFromOutside(entry)
        // The form still shows what it read before the change from outside.
        let other = AutomationFolderEdit.write(path: "PROMPT.md", data: Data("Newer".utf8))
        let stale = try await fixture.automations.edit(entry.slug, shown: saved.hash, edits: [other])
        #expect(stale.allowRequest != nil)
    }

    @Test("Each changed version told once, joined as ×N; none for what the program told or the user's own save")
    func changeNotices() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let entry = try await fixture.create()
        let app = fixture.app
        let notices: () -> [Notice] = {
            let stacks = app.appWindows.windows.flatMap { app.noticeCenter.stack(in: .project($0.id)) }
            return (stacks + app.noticeCenter.stack(in: .settings) + app.noticeCenter.history).filter { notice in
                if case .automation(.changed) = notice.content { true } else { false }
            }
        }
        let changed = { notices().reduce(0) { $0 + $1.count } }
        try fixture.changeFromOutside(entry)
        await fixture.automations.refresh()
        await fixture.automations.refresh()
        #expect(changed() == 1)

        try fixture.changeFromOutside(entry, text: "Something else.")
        await fixture.automations.refresh()
        #expect(changed() == 2)
        #expect(notices().count == 1)

        let shown = try #require(fixture.automations.entry(slug: entry.slug)?.hash)
        let edit = AutomationFolderEdit.write(path: "PROMPT.md", data: Data("Mine".utf8))
        try await fixture.automations.edit(entry.slug, shown: shown, edits: [edit])
        #expect(changed() == 2)
    }

    @Test("The job follows the ticks; retryLater tries again at the next tick; turnedOff shows until it is on again")
    func jobFollowsTicks() async throws {
        let fixture = try AutomationsFixture(ownsJob: true)
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        #expect(!fixture.control.calls.contains("bootstrap"))

        fixture.control.set(status: .leaving, bootstrapStatus: 5)
        try await fixture.automations.setEnabled(true, slug: entry.slug)
        #expect(!fixture.control.calls.contains("bootstrap"))
        #expect(fixture.automations.isTurnedOffInLoginItems == false)

        // The copy left, and macOS still refuses: nothing in the way, so the item is off in Login Items.
        fixture.control.set(status: .notLoaded)
        await fixture.automations.tick()
        #expect(fixture.control.calls.contains("bootstrap"))
        #expect(fixture.automations.isTurnedOffInLoginItems)

        fixture.control.set(bootstrapStatus: 0)
        await fixture.automations.tick()
        #expect(fixture.automations.isTurnedOffInLoginItems == false)

        let calls = fixture.control.calls.count
        await fixture.automations.tick()
        #expect(fixture.control.calls.count == calls)

        try await fixture.automations.setEnabled(false, slug: entry.slug)
        #expect(fixture.control.calls.contains("bootout"))
    }

    @Test("A host that does not answer, as one stopping while the app quits, keeps the automations and the job")
    func silentHostKeepsJob() async throws {
        let fixture = try AutomationsFixture(ownsJob: true)
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        try await fixture.automations.setEnabled(true, slug: entry.slug)
        #expect(fixture.control.calls.contains("bootstrap"))

        fixture.host.goSilent()
        await fixture.automations.refresh()
        #expect(!fixture.control.calls.contains("bootout"))
        #expect(fixture.automations.hasTicks)
        let file = try #require(fixture.automations.services?.launchAgent.plist)
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    @Test("Off: the mode goes first, then Stop all, then the job goes")
    func setOff() async throws {
        let fixture = try AutomationsFixture(ownsJob: true)
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        try await fixture.automations.setEnabled(true, slug: entry.slug)
        try await fixture.automations.setMode(.off)
        #expect(AutomationModeStore(folder: fixture.support.url).read() == .off)
        #expect(fixture.requests.pending().map(\.action) == [.stopAll])
        #expect(fixture.control.calls.last == "bootout")
    }

    @Test("A launch that is not the user's real one neither installs nor removes a job")
    func notOwnedJob() async throws {
        let fixture = try AutomationsFixture(ownsJob: false)
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        try await fixture.automations.setEnabled(true, slug: entry.slug)
        try await fixture.automations.setMode(.off)
        try await fixture.automations.setMode(.always)
        #expect(fixture.control.calls.isEmpty)
    }

    @Test("While Drakkar is open: the program starts at each tick with a tick set; the mode is kept in its file")
    func whileOpenStartsProgram() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        try await fixture.automations.setMode(.whileOpen)
        #expect(AutomationModeStore(folder: fixture.support.url).read() == .whileOpen)
        await fixture.automations.tick()
        #expect(fixture.processes.requests.isEmpty)

        try await fixture.automations.setEnabled(true, slug: entry.slug)
        await fixture.automations.tick()
        #expect(fixture.processes.requests.count == 1)
        await fixture.automations.tick()
        #expect(fixture.processes.requests.count == 2)

        try await fixture.automations.setMode(.always)
        await fixture.automations.tick()
        #expect(fixture.processes.requests.count == 2)
    }

    @Test("Off stops what runs through a request, and Run now still works")
    func offMode() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        try await fixture.automations.setMode(.off)
        #expect(fixture.requests.pending().contains { $0.action == .stopAll })
        try await fixture.automations.runNow(id)
        #expect(fixture.requests.pending().contains { $0.action == .runNow(automationID: id) })
    }

    @Test("A Run now a program on its way out left wakes the program again at the next tick, whatever the mode")
    func leftRunNowWakesTheProgram() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        try await fixture.automations.setMode(.off)
        await fixture.automations.tick()
        let woken = fixture.processes.requests.count

        // The copy the click woke found the old one still there and ended; the old one left the request.
        try fixture.requests.submit(.runNow(automationID: id), now: Date())
        await fixture.automations.tick()

        #expect(fixture.processes.requests.count == woken + 1)
    }

    @Test("An answer a program on its way out left wakes the program again at the next tick, whatever the mode")
    func leftAnswerWakesTheProgram() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        try await fixture.automations.setMode(.off)
        await fixture.automations.tick()
        let woken = fixture.processes.requests.count

        // The scheduler that took the answer began to retire before it resumed the session and left the request.
        try fixture.requests.submit(.answer(itemID: UUID(), label: "Yes"), now: Date())
        await fixture.automations.tick()

        #expect(fixture.processes.requests.count == woken + 1)
    }

    @Test("1 running comes from the program's records; Stop all asks and tells; 1 running leads to that run")
    func oneRunning() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let (entry, run) = try await fixture.taskAutomation()
        let id = try #require(entry.automation?.id)
        await fixture.automations.refreshRuns()
        #expect(fixture.automations.running.map(\.id) == [run.id])
        #expect(fixture.automations.runningRuns(of: id).map(\.id) == [run.id])
        let row = try #require(fixture.automations.entry(id: id))
        #expect(fixture.automations.canRunNow(row) == false)
        await #expect(throws: AutomationActionError.running(name: "Morning logs")) {
            try await fixture.automations.delete(entry.slug)
        }

        fixture.automations.showRunning()
        #expect(
            fixture.automations.automationToShow == AutomationShowRequest(automation: id, page: .runs(run.id))
        )
        fixture.automations.showHandled()
        #expect(fixture.automations.automationToShow == nil)

        try await fixture.automations.stopAll()
        #expect(fixture.requests.pending().contains { $0.action == .stopAll })

        var finished = run
        finished.status = .done
        try fixture.runs.write(finished)
        await fixture.automations.refreshRuns()
        #expect(fixture.automations.running.isEmpty)
        #expect(await fixture.automations.runs(of: id).map(\.status) == [.done])
    }

    @Test("Rename keeps the folder and refuses a name that's taken; Delete offers Undo; files of data/ need no Allow")
    func renameDeleteData() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let entry = try await fixture.create()
        try await fixture.create("Weekly")

        await #expect(throws: AutomationActionError.self) {
            try await fixture.automations.rename(entry.slug, to: "weekly")
        }
        await #expect(throws: AutomationActionError.self) {
            try await fixture.automations.rename(entry.slug, to: "  ")
        }
        try await fixture.automations.rename(entry.slug, to: "Evening logs")
        let renamed = try #require(fixture.automations.entry(slug: entry.slug))
        #expect(renamed.displayName == "Evening logs")
        #expect(renamed.isRunnable)
        #expect(fixture.automations.newAutomationName == "Untitled")

        try await fixture.automations.writeData(Data("seen".utf8), path: "data/seen.txt", in: entry.slug)
        await fixture.automations.refresh()
        #expect(fixture.automations.entry(slug: entry.slug)?.isRunnable == true)
        let files = try await fixture.automations.files(of: entry.slug)
        #expect(files.map(\.path) == ["PROMPT.md", "data/seen.txt"])
        #expect(files[1].isData)
        #expect(try await fixture.automations.read("data/seen.txt", in: entry.slug) == Data("seen".utf8))
        await #expect(throws: AutomationActionError.self) {
            try await fixture.automations.read("../other/PROMPT.md", in: entry.slug)
        }
        await #expect(throws: AutomationActionError.self) {
            try await fixture.automations.writeData(Data(), path: "PROMPT.md", in: entry.slug)
        }

        try await fixture.automations.delete(entry.slug)
        #expect(fixture.automations.entry(slug: entry.slug) == nil)
        let deletion = try #require(
            fixture.told.lazy.compactMap { told -> AutomationDeletion? in
                if case .deleted(let deletion) = told { return deletion }
                return nil
            }.first
        )
        #expect(deletion.name == "Evening logs")
        try await fixture.automations.undoDelete(deletion)
        #expect(fixture.automations.entry(slug: entry.slug)?.isRunnable == true)
    }

    // MARK: - Failures

    @Test("A failure's code is explained by Drakkar or by the agent of its automation; an unknown code is not")
    func failureExplanation() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let failure = { (code: String?, automation: UUID) in
            try fixture.item(.failure(reason: "Broke", lastOutput: nil, errorCode: code), automation: automation)
        }
        let automations = fixture.automations

        let blocked = try failure("network_edge_blocked", id)
        #expect(automations.agent(of: blocked) == entry.automation?.agent)
        let title = automations.failureExplanation(of: blocked)?.title
        #expect(title == "Network blocked before Anthropic’s API (HTTP 403)")
        // The automation is gone: the default agent explains its codes.
        let orphan = try failure("network_edge_blocked", UUID())
        #expect(automations.agent(of: orphan) == .defaultAgent)
        #expect(automations.failureExplanation(of: orphan)?.link?.title == "Supported regions")

        let timeout = try failure(RunFailureCode.timeout, id)
        #expect(automations.failureExplanation(of: timeout) == RunFailureExplanation.ofDrakkar(RunFailureCode.timeout))
        #expect(automations.failureExplanation(of: try failure("some_new_gate", id)) == nil)
        #expect(automations.failureExplanation(of: try failure(nil, id)) == nil)
        #expect(automations.failureExplanation(of: try fixture.item(.digest, automation: id)) == nil)
    }

    @Test("A failure's output reads line by line as its agent's lines do: no JSON, a script's line as it is")
    func readableOutput() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let output = [
            "Collect file: data/collect.md",
            #"{"type":"system","subtype":"init","session_id":"s","model":"claude-opus-5-5"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/a"}}]}}"#,
            #"{"type":"assistant","is_api_error_message":true,"api_error_status":403,"api_error":"network_edge_blocked"}"#,
            #"{"type":"result","is_error":true,"usage":{"input_tokens":0,"output_tokens":0}}"#,
            "",
        ].joined(separator: "\n")
        let failure = InboxItem.Kind.failure(reason: "Broke", lastOutput: output, errorCode: nil)
        let item = try fixture.item(failure, automation: id)
        let lines = fixture.automations.readableOutput(of: item)
        #expect(
            lines.map(\.text) == [
                "Collect file: data/collect.md",
                "session started · model claude-opus-5-5",
                "⏺ Read  /a",
                "API response: 403 network_edge_blocked",
                "run ended with an error · 0 tokens",
            ]
        )
        #expect(lines.map(\.errorText) == [nil, nil, nil, "403 network_edge_blocked", nil])
        #expect(fixture.automations.readableOutput(of: try fixture.item(.digest, automation: id)).isEmpty)

        // The project is the one the item recorded for its run, not one read from the output.
        let inProject = try fixture.item(failure, automation: id, projectPath: "/projects/billing")
        #expect(
            fixture.automations.readableOutput(of: inProject).map(\.text)[1]
                == "session started · model claude-opus-5-5 · project billing"
        )
    }
}

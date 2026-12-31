import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The agent of the Scratch window: its starts, sessions, states and notices, outside every project.
@MainActor
@Suite("Scratch store", .hangGuard)
struct ScratchStoreTests {
    private static let support = URL(filePath: "/support/", directoryHint: .isDirectory)
    private static let defaultFolder = support.appending(path: "scratch", directoryHint: .isDirectory)
    private static let notes = URL(filePath: "/notes/", directoryHint: .isDirectory)
    private static let savedTab = UUID()

    private struct Fixture {
        let harness: Harness
        let project: ProjectStore
        let window: WindowModel

        var app: AppStore { harness.store }
        var scratch: ScratchStore { harness.store.scratch }

        /// Sends a hook input as Claude Code writes it, as the hook server read it at `date` when given.
        ///
        /// It comes from `pane`, the tab's in front by default.
        func post(_ json: String, from pane: PaneModel? = nil, at date: Date? = nil) throws {
            let pane = try #require(pane ?? scratch.activeTab?.pane)
            var event = try ClaudeHookEvent(json: Data(json.utf8), agentID: pane.agentID)
            event.receivedAt = date
            app.handle(event)
        }

        /// Shows the window, with a project window key in Drakkar in front, and waits for the agent's command.
        func openWindow() async throws -> PaneModel {
            app.appWindows.keyWindowID = window.id
            scratch.show()
            return try await started()
        }

        /// The pane once it has a command to run.
        func started() async throws -> PaneModel {
            #expect(await eventually { scratch.activeTab?.pane?.command != nil })
            return try #require(scratch.activeTab?.pane)
        }

        /// Opens another tab and waits for its command.
        func openTab(_ kind: ScratchTabKind) async throws -> PaneModel {
            scratch.newTab(kind, on: nil)
            return try await started()
        }

        /// The session of the pane, after the agent reported its start.
        func sessionStarted() throws {
            let pane = try #require(scratch.activeTab?.pane)
            app.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.sessionID ?? "", agentID: pane.agentID))
        }
    }

    private func fixture(
        settings: ScratchSettings = ScratchSettings(),
        saved: ScratchState? = nil,
        cleanSettings: URL? = URL(filePath: "/hooks-clean.json")
    ) async throws -> Fixture {
        let harness = unstarted(settings: settings, saved: saved, cleanSettings: cleanSettings)
        let project = await harness.open()
        return Fixture(harness: harness, project: project, window: try #require(harness.store.appWindows.windows.first))
    }

    /// An app that has not read its state yet.
    private func unstarted(
        settings: ScratchSettings = ScratchSettings(),
        saved: ScratchState? = nil,
        cleanSettings: URL? = URL(filePath: "/hooks-clean.json")
    ) -> Harness {
        let harness = Harness(
            writeHookSettings: { _ in
                ClaudeLaunchFiles(settings: URL(filePath: "/hooks.json"), cleanSettings: cleanSettings)
            },
            supportFolder: Self.support,
            turns: .harness(
                wakeGrace: .milliseconds(50),
                probeInterval: .milliseconds(20),
                checkInterval: .milliseconds(20)
            )
        )
        harness.settings.current.withLock { $0.scratch = settings }
        if let saved { harness.appState.saved.withLock { $0 = AppState(scratch: saved) } }
        harness.files.add(Self.notes, .folder)
        return harness
    }

    /// Gives the tasks a request started the time to run.
    private func letTasksRun() async {
        for _ in 0..<100 { await Task.yield() }
    }

    private func record(_ id: String, in folder: URL = Self.notes) -> ScratchSessionRecord {
        ScratchSessionRecord(id: id, agent: .claude, folder: folder)
    }

    /// A saved window with one tab, on `session`.
    private func state(on session: String, sessions: [ScratchSessionRecord]) -> ScratchState {
        let tab = ScratchTabRecord(id: Self.savedTab, kind: .agent, session: session)
        return ScratchState(tabs: [tab], activeTab: tab.id, sessions: sessions)
    }

    private func summary(_ id: String, title: String, updated: TimeInterval) -> SessionSummary {
        SessionSummary(
            id: id,
            agent: .claude,
            cwd: Self.notes,
            title: title,
            titleSource: .generated,
            branch: nil,
            messageCount: 2,
            startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: updated),
            isHeadless: false,
            transcript: URL(filePath: "/t/\(id).jsonl")
        )
    }

    // MARK: - The first open

    @Test("The first open starts a clean agent in the default folder, made if needed, with nothing in the project")
    func firstOpen() async throws {
        let fixture = try await fixture()
        #expect(fixture.scratch.activeTab?.pane == nil)
        #expect(try await fixture.harness.files.kind(of: Self.defaultFolder) == nil)

        let pane = try await fixture.openWindow()

        #expect(try await fixture.harness.files.kind(of: Self.defaultFolder) == .folder)
        #expect(pane.directory == Self.defaultFolder)
        let command = try #require(pane.command?.command)
        #expect(command.contains("--permission-mode default"))
        #expect(command.contains("/hooks-clean.json"))
        #expect(!command.contains("/hooks.json"))
        #expect(!command.contains("--mcp-config"))
        #expect(fixture.project.tabs.isEmpty)
        #expect(fixture.app.place(ofAgent: pane.agentID) == nil)
        #expect(fixture.scratch.activeTab?.session == pane.sessionID)
        #expect(fixture.scratch.activeTab?.screen == .running)
    }

    @Test("Its session start gets no context, and no project hears of its status")
    func outsideProjects() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let context = await fixture.harness.hooks.sessionStartContext(
            ofAgent: pane.agentID,
            session: pane.sessionID ?? "",
            reason: .startup
        )
        #expect(context == nil)
        try fixture.sessionStarted()
        try fixture.post(Hook.prompt(pane.sessionID))
        #expect(pane.status == .working)
        #expect(fixture.app.busyPlaces(in: fixture.project).isEmpty)
        #expect(fixture.project.unseenEvent == nil)
    }

    @Test("A relaunch resumes the saved session in its old folder, with the mode the settings name now")
    func relaunchResumes() async throws {
        let saved = state(on: "s1", sessions: [record("s1")])
        let fixture = try await fixture(
            settings: ScratchSettings(
                folder: "/elsewhere",
                permissionModes: [.claude: ClaudePermissionMode.acceptEdits.id]
            ),
            saved: saved
        )
        let pane = try await fixture.openWindow()
        #expect(pane.directory == Self.notes)
        #expect(pane.command?.directory == Self.notes)
        let command = try #require(pane.command?.command)
        #expect(command.contains("--resume s1"))
        #expect(command.contains("--permission-mode acceptEdits"))
        #expect(pane.sessionID == "s1")
        #expect(fixture.scratch.activeTab?.session == "s1")
    }

    @Test("A show before the state is read takes effect right after it, on the saved session")
    func showBeforeRestore() async throws {
        let saved = state(on: "s1", sessions: [record("s1"), record("s2")])
        let harness = unstarted(saved: saved)
        let scratch = harness.store.scratch

        scratch.show()
        await letTasksRun()
        #expect(scratch.activeTab?.pane == nil)
        #expect(!scratch.isShown)

        await harness.store.start(launchDirectory: nil)

        #expect(scratch.isShown)
        #expect(scratch.wantsKeyboard)
        #expect(await eventually { scratch.activeTab?.pane?.command != nil })
        let pane = try #require(scratch.activeTab?.pane)
        #expect(pane.sessionID == "s1")
        #expect(try #require(pane.command?.command).contains("--resume s1"))
        #expect(scratch.activeTab?.session == "s1")
        let state = try #require(harness.store.stateKeeper.snapshot().scratch)
        #expect(state.sessions.map(\.id) == ["s1", "s2"])
    }

    @Test("A notice clicked before the state is read shows the window right after it, with nothing saved too")
    func noticeBeforeRestoreWithNothingSaved() async throws {
        let harness = unstarted()
        let scratch = harness.store.scratch

        harness.store.showTab(id: NoticeSource.scratchTab.uuidString)
        await letTasksRun()
        #expect(scratch.activeTab?.pane == nil)

        await harness.store.start(launchDirectory: nil)

        #expect(scratch.isShown)
        #expect(await eventually { scratch.activeTab?.pane?.command != nil })
        let pane = try #require(scratch.activeTab?.pane)
        #expect(scratch.activeTab?.session == pane.sessionID)
        #expect(try #require(harness.store.stateKeeper.snapshot().scratch).sessions.map(\.id) == [pane.sessionID])
    }

    @Test("A window hidden again before the state is read stays hidden, and nothing starts")
    func hideBeforeRestore() async throws {
        let saved = state(on: "s1", sessions: [record("s1")])
        let harness = unstarted(saved: saved)
        let scratch = harness.store.scratch

        scratch.show()
        scratch.hide()
        await harness.store.start(launchDirectory: nil)
        await letTasksRun()

        #expect(!scratch.isShown)
        #expect(scratch.activeTab?.pane == nil)
        #expect(scratch.activeTab?.session == "s1")
    }

    @Test("A relaunch without a transcript starts a new session in the folder the settings name")
    func relaunchWithoutTranscript() async throws {
        let saved = state(on: "s1", sessions: [record("s1", in: Self.defaultFolder)])
        let fixture = try await fixture(settings: ScratchSettings(folder: "/notes"), saved: saved)
        fixture.harness.sessions.lostTranscripts.withLock { $0 = ["s1"] }
        let pane = try await fixture.openWindow()
        #expect(pane.directory.path(percentEncoded: false).hasPrefix("/notes"))
        let command = try #require(pane.command?.command)
        #expect(command.contains("--session-id"))
        #expect(!command.contains("--resume"))
        #expect(fixture.scratch.activeTab?.session == pane.sessionID)
    }

    @Test("A relaunch drops the saved session that has no transcript and keeps the others")
    func relaunchDropsEmptySession() async throws {
        let saved = state(on: "s1", sessions: [record("s1"), record("s2")])
        let fixture = try await fixture(saved: saved)
        fixture.harness.sessions.lostTranscripts.withLock { $0 = ["s1"] }
        let pane = try await fixture.openWindow()
        let session = try #require(pane.sessionID)
        #expect(session != "s1")
        let state = try #require(fixture.app.stateKeeper.snapshot().scratch)
        #expect(state.tabs.map(\.session) == [session])
        #expect(state.sessions.map(\.id) == [session, "s2"])
    }

    @Test("A relaunch whose new session finds no folder still drops the session without a transcript")
    func relaunchDropsEmptySessionWithoutFolder() async throws {
        let gone = URL(filePath: "/gone/", directoryHint: .isDirectory)
        let saved = state(on: "s1", sessions: [record("s1")])
        let fixture = try await fixture(settings: ScratchSettings(folder: "/gone"), saved: saved)
        fixture.harness.sessions.lostTranscripts.withLock { $0 = ["s1"] }
        fixture.app.appWindows.keyWindowID = fixture.window.id
        fixture.scratch.show()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.screen == .didNotStart(.folderNotFound(gone, home: .homeDirectory))
            }
        )
        #expect(fixture.scratch.activeTab?.session == nil)
        #expect(fixture.app.stateKeeper.snapshot().scratch?.sessions.isEmpty == true)
    }

    @Test("The sessions go into the saved state, and an older file loads without them")
    func savedState() async throws {
        let fixture = try await fixture()
        #expect(fixture.app.stateKeeper.snapshot().scratch == nil)
        let pane = try await fixture.openWindow()
        let saved = try #require(fixture.app.stateKeeper.snapshot().scratch)
        #expect(saved.tabs.map(\.session) == [pane.sessionID])
        #expect(saved.sessions == [record(try #require(pane.sessionID), in: Self.defaultFolder)])
        #expect(saved.activeTab == fixture.scratch.activeTab?.id)

        let data = try JSONEncoder().encode(fixture.app.stateKeeper.snapshot())
        #expect(try JSONDecoder().decode(AppState.self, from: data).scratch == saved)
        let withoutScratch = #"{"version":4,"projects":[],"groups":[],"windows":[]}"#
        #expect(try JSONDecoder().decode(AppState.self, from: Data(withoutScratch.utf8)).scratch == nil)
    }

    // MARK: - Sessions

    @Test("A folder changed in the settings leaves the open tab alone; a new one takes it")
    func folderChange() async throws {
        let fixture = try await fixture()
        let first = try await fixture.openWindow()
        let session = try #require(first.sessionID)
        try fixture.post(Hook.prompt(session))

        var settings = fixture.app.settings
        settings.scratch.folder = Self.notes.path(percentEncoded: false)
        settings.scratch[permissionModeOf: .claude] = ClaudePermissionMode.plan.id
        await fixture.app.appSettings.save(settings)
        #expect(fixture.scratch.activeTab?.pane === first)
        #expect(fixture.scratch.activeTab?.session == session)
        #expect(fixture.app.stateKeeper.snapshot().scratch?.sessions.first == record(session, in: Self.defaultFolder))

        let second = try await fixture.openTab(.agent)
        #expect(second.directory == Self.notes)
        #expect(try #require(second.command?.command).contains("--permission-mode plan"))
        #expect(fixture.scratch.activeTab?.session == second.sessionID)
        // The old one keeps its folder, for a resume.
        let sessions = try #require(fixture.app.stateKeeper.snapshot().scratch?.sessions)
        #expect(sessions.contains(record(session, in: Self.defaultFolder)))
    }

    @Test("A start whose folder is still looked for when another start comes gives way to it")
    func newerStartWins() async throws {
        let fixture = try await fixture()
        let first = try await fixture.openWindow()
        var settings = fixture.app.settings
        settings.scratch.folder = Self.notes.path(percentEncoded: false)
        await fixture.app.appSettings.save(settings)
        let app = fixture.app
        let notes = Self.notes.standardizedFileURL.path(percentEncoded: false)
        fixture.harness.files.beforeAnswer.withLock { hook in
            hook = { url in
                guard url.standardizedFileURL.path(percentEncoded: false) == notes else { return }
                // While the folder of the first New is looked for, the settings go back and New comes again.
                await Task { @MainActor in
                    var settings = app.settings
                    settings.scratch.folder = nil
                    await app.appSettings.save(settings)
                    app.scratch.activeTab?.startNewSession()
                }.value
            }
        }

        fixture.scratch.activeTab?.startNewSession()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane?.command != nil && fixture.scratch.activeTab?.pane !== first
            }
        )
        let started = try #require(fixture.scratch.activeTab?.pane)
        #expect(started.directory == Self.defaultFolder)
        #expect(fixture.app.stateKeeper.snapshot().scratch?.sessions.contains { $0.folder == Self.notes } != true)
    }

    @Test("New session under an agent that ended drops a session that never got a prompt: nothing can resume it")
    func newDropsEmptySession() async throws {
        let fixture = try await fixture()
        let first = try await fixture.openWindow()
        let session = try #require(first.sessionID)
        fixture.scratch.activeTab?.startNewSession()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane?.command != nil && fixture.scratch.activeTab?.pane !== first
            }
        )
        #expect(fixture.app.stateKeeper.snapshot().scratch?.sessions.contains { $0.id == session } == false)
    }

    @Test("/clear moves the tab to the new session and keeps the old one in the history")
    func clearFollows() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let old = try #require(pane.sessionID)
        try fixture.post(Hook.prompt(old))
        let cleared = "1f5b2d90-acde-4be2-9d06-8e9fa0b1c2d3"
        fixture.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: cleared, agentID: pane.agentID, source: "clear")
        )
        #expect(pane.sessionID == cleared)
        #expect(fixture.scratch.activeTab?.session == cleared)
        let sessions = try #require(fixture.app.stateKeeper.snapshot().scratch?.sessions)
        #expect(sessions.map(\.id) == [cleared, old])
        #expect(sessions.allSatisfy { $0.folder == Self.defaultFolder })
    }

    @Test("Resuming a session that runs in another process forks it, and the new tab goes on with the fork")
    func resumeForksRunningElsewhere() async throws {
        let saved = state(on: "s1", sessions: [record("s1"), record("s2")])
        let fixture = try await fixture(saved: saved)
        let first = try await fixture.openWindow()
        fixture.harness.sessions.live.withLock {
            $0 = [AgentPresence(pid: 4321, sessionID: "s2", status: .idle, statusUpdatedAt: nil)]
        }
        fixture.scratch.open(session: "s2")
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane?.command != nil && fixture.scratch.activeTab?.pane !== first
            }
        )
        let pane = try #require(fixture.scratch.activeTab?.pane)
        let command = try #require(pane.command?.command)
        #expect(command.contains("--resume s2"))
        #expect(command.contains("--fork-session"))
        #expect(pane.directory == Self.notes)
        #expect(fixture.scratch.activeTab?.session == pane.sessionID)
        #expect(pane.sessionID != "s2")
    }

    @Test("A project's resume of the session Scratch runs forks it; Scratch's stopped agent no longer counts")
    func projectSeesScratchSession() async throws {
        let saved = state(on: "s1", sessions: [record("s1"), record("s2")])
        let fixture = try await fixture(saved: saved)
        let first = try await fixture.openWindow()
        #expect(first.sessionID == "s1")

        let tab = fixture.project.tabState.addTab(
            in: fixture.project.main.path,
            kind: .claude,
            start: .resume(sessionID: "s1")
        )
        let projectPane = try #require(tab.agentPane)
        #expect(await eventually { projectPane.command != nil })
        #expect(try #require(projectPane.command?.command).contains("--fork-session"))

        // The session is free again once its Scratch tab closed, and resuming it where it is is no fork.
        fixture.scratch.close(try #require(fixture.scratch.tab(of: first)))
        let main = fixture.project.main.path
        let other = fixture.project.tabState.addTab(in: main, kind: .claude, start: .resume(sessionID: "s1"))
        let otherPane = try #require(other.agentPane)
        #expect(await eventually { otherPane.command != nil })
        #expect(!(try #require(otherPane.command?.command).contains("--fork-session")))
    }

    @Test("The history lists the sessions no tab has open, with their titles, newest first")
    func history() async throws {
        let saved = state(on: "s1", sessions: [record("s1"), record("s2"), record("s3"), record("gone")])
        let fixture = try await fixture(saved: saved)
        fixture.harness.sessions.summaries.withLock {
            $0 = [
                summary("s1", title: "Current", updated: 10),
                summary("s2", title: "Older", updated: 20),
                summary("s3", title: "Newer", updated: 30),
                summary("foreign", title: "Someone else's", updated: 40),
            ]
        }
        let rows = await fixture.scratch.history()
        #expect(rows.map(\.id) == ["s3", "s2"])
        #expect(rows.map(\.title) == ["Newer", "Older"])
        #expect(rows.map(\.machine) == [nil, nil])

        fixture.scratch.open(session: "s3")
        #expect(await fixture.scratch.history().map(\.id) == ["s2"])
        fixture.scratch.tabs.forEach(fixture.scratch.close)
        #expect(await fixture.scratch.history().map(\.id) == ["s3", "s2", "s1"])
    }

    @Test("What the history last listed is known at once, without the sessions a tab has open since")
    func knownHistory() async throws {
        let saved = state(on: "s1", sessions: [record("s1"), record("s2"), record("s3")])
        let fixture = try await fixture(saved: saved)
        fixture.harness.sessions.summaries.withLock {
            $0 = [summary("s2", title: "Older", updated: 20), summary("s3", title: "Newer", updated: 30)]
        }
        let listed = await fixture.scratch.history()
        #expect(fixture.scratch.knownHistory == listed && listed.map(\.id) == ["s3", "s2"])
        fixture.harness.sessions.summaries.withLock { $0 = [] }
        fixture.scratch.open(session: "s3")
        #expect(fixture.scratch.knownHistory?.map(\.title) == ["Older"])
    }

    @Test("A new session is New session in its tab, and in no history, until the agent writes a transcript")
    func historyOfNewSession() async throws {
        let fixture = try await fixture()
        _ = try await fixture.openWindow()
        let tab = try #require(fixture.scratch.activeTab)
        #expect(fixture.scratch.title(of: tab) == ScratchStore.newSessionTitle)
        fixture.scratch.close(tab)
        #expect(await fixture.scratch.history().isEmpty)
        #expect(fixture.app.stateKeeper.snapshot().scratch?.sessions.isEmpty != false)
    }

    @Test("Hiding leaves the agent running; closing every project window leaves the window as it is")
    func windows() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        fixture.scratch.hide()
        #expect(!fixture.scratch.isShown)
        #expect(fixture.scratch.activeTab?.pane === pane)

        fixture.scratch.show()
        fixture.app.appWindows.closeWindow(fixture.window)
        #expect(fixture.app.appWindows.windows.isEmpty)
        #expect(fixture.scratch.isShown)
        #expect(fixture.scratch.activeTab?.pane === pane)
    }

    // MARK: - The window

    @Test("The command shows the hidden window, gives the shown one the keyboard, and hides the one that has it")
    func commandStates() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        #expect(!scratch.isShown)

        scratch.toggle()
        #expect(scratch.isShown)
        #expect(scratch.wantsKeyboard)
        let pane = try await fixture.started()
        scratch.keyboardRequestHandled()
        scratch.windowKeyChanged(true)

        // The user clicks a project: the window stays, and the command brings the keyboard back first.
        scratch.windowKeyChanged(false)
        #expect(scratch.isShown)
        #expect(!scratch.wantsKeyboard)
        scratch.toggle()
        #expect(scratch.isShown)
        #expect(scratch.wantsKeyboard)
        scratch.keyboardRequestHandled()
        scratch.windowKeyChanged(true)

        scratch.toggle()
        #expect(!scratch.isShown)
        #expect(!scratch.isKey)
        #expect(!scratch.wantsKeyboard)
        #expect(scratch.activeTab?.pane === pane)

        scratch.toggle()
        #expect(scratch.isShown)
        #expect(scratch.activeTab?.pane === pane)
    }

    @Test("The rail's icon hides the window in front, wherever the keyboard is, and brings forward one behind")
    func railSwitch() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        scratch.switchShown(isInFront: false)
        #expect(scratch.isShown)
        let pane = try await fixture.started()
        scratch.keyboardRequestHandled()

        scratch.switchShown(isInFront: false)
        #expect(scratch.isShown)
        #expect(scratch.wantsKeyboard)
        scratch.keyboardRequestHandled()

        scratch.switchShown(isInFront: true)
        #expect(!scratch.isShown)
        #expect(!scratch.wantsKeyboard)
        #expect(scratch.activeTab?.pane === pane)
    }

    @Test("Nothing hides the window while something over it holds it; the command still gives it the keyboard")
    func heldWindow() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        let window = FakeScratchWindow()
        window.holdsWindow = true
        scratch.windowDelegate = window
        scratch.show()
        _ = try await fixture.started()
        scratch.keyboardRequestHandled()
        scratch.windowKeyChanged(true)

        scratch.toggle()
        #expect(scratch.isShown)
        scratch.switchShown(isInFront: true)
        #expect(scratch.isShown)
        scratch.hide()
        #expect(scratch.isShown)

        scratch.windowKeyChanged(false)
        scratch.toggle()
        #expect(scratch.isShown)
        #expect(scratch.wantsKeyboard)

        window.holdsWindow = false
        scratch.hide()
        #expect(!scratch.isShown)
    }

    @Test("The window on the desktop on screen, with Drakkar in front, counts as seen, with the keyboard or not")
    func windowVisibility() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        let window = FakeScratchWindow()
        scratch.windowDelegate = window
        #expect(!scratch.isVisible)
        scratch.show()
        _ = try await fixture.started()
        #expect(scratch.isVisible)

        scratch.windowKeyChanged(true)
        #expect(scratch.isVisible)
        scratch.windowKeyChanged(false)
        #expect(scratch.isVisible)

        fixture.app.appWindows.isActive = false
        #expect(!scratch.isVisible)
        fixture.app.appWindows.isActive = true
        #expect(scratch.isVisible)

        window.isOnActiveDesktop = false
        #expect(!scratch.isVisible)
        window.isOnActiveDesktop = true
        #expect(scratch.isVisible)

        scratch.hide()
        #expect(!scratch.isVisible)
    }

    @Test("Hidden, the agent leaves a notice and a dot; the window coming on screen takes them off")
    func windowTakesOffTheDot() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        let window = FakeScratchWindow()
        scratch.windowDelegate = window
        scratch.show()
        let pane = try await fixture.started()
        scratch.keyboardRequestHandled()
        let session = pane.sessionID
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        await fixture.harness.noticesTold()
        #expect(!stackHolds(fixture))
        #expect(scratch.unseenEvent == nil)

        scratch.hide()
        window.isOnActiveDesktop = false
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        await fixture.harness.noticesTold()
        #expect(stackHolds(fixture))
        #expect(scratch.unseenEvent == .done)

        // Asked to show, it is on no desktop until the UI has put it there.
        scratch.show()
        #expect(scratch.unseenEvent == .done)
        scratch.keyboardRequestHandled()
        window.isOnActiveDesktop = true
        scratch.windowKeyChanged(true)
        #expect(scratch.unseenEvent == nil)
        #expect(!stackHolds(fixture))
    }

    @Test("Shown on another desktop, the agent leaves a notice; coming to that desktop takes it off")
    func anotherDesktop() async throws {
        let fixture = try await fixture()
        let scratch = fixture.scratch
        let window = FakeScratchWindow()
        scratch.windowDelegate = window
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        scratch.keyboardRequestHandled()

        window.isOnActiveDesktop = false
        scratch.desktopChanged()
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        await fixture.harness.noticesTold()
        #expect(stackHolds(fixture))
        #expect(scratch.unseenEvent == .done)

        window.isOnActiveDesktop = true
        scratch.desktopChanged()
        #expect(!stackHolds(fixture))
        #expect(scratch.unseenEvent == nil)
    }

    @Test("Without a project window the agent's notice goes to the history and the banner of the background")
    func noticeWithoutWindows() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        fixture.app.appWindows.closeWindow(fixture.window)
        fixture.scratch.hide()
        fixture.app.appWindows.isActive = false
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        #expect(await eventually { fixture.harness.notifier.posted.withLock { !$0.isEmpty } })
        #expect(fixture.app.noticeCenter.stacks.values.joined().allSatisfy { !$0.source.isScratch })
        #expect(fixture.scratch.unseenEvent == .done)

        fixture.app.showTab(id: NoticeSource.scratchTab.uuidString)
        #expect(fixture.scratch.isShown)
    }

    @Test("The window's frame is saved under its own key")
    func savedFrame() throws {
        let frame = ScratchWindowSavedFrame(x: 100, y: 200, width: 760, height: 520)
        let sizes = try JSONDecoder().decode(
            PanelSizes.self,
            from: JSONEncoder().encode(PanelSizes(scratchWindow: frame))
        )
        #expect(sizes.scratchWindow == frame)
    }

    // MARK: - What did not start

    @Test("A folder that is gone tells its path; Try again starts once it is back")
    func folderNotFound() async throws {
        let gone = URL(filePath: "/gone/", directoryHint: .isDirectory)
        let saved = state(on: "s1", sessions: [record("s1", in: gone)])
        let fixture = try await fixture(saved: saved)
        fixture.app.appWindows.keyWindowID = fixture.window.id
        fixture.scratch.show()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.screen == .didNotStart(.folderNotFound(gone, home: .homeDirectory))
            }
        )
        #expect(fixture.scratch.activeTab?.pane == nil)
        #expect(fixture.scratch.status == .error)
        #expect(fixture.scratch.activeTab?.statusWord == "error")
        #expect(fixture.scratch.activeTab?.didNotStartTitle == "Claude didn't start")
        #expect(ScratchStartFailure.folderNotFound(gone, home: .homeDirectory).reason == "folder not found: /gone")

        fixture.harness.files.add(gone, .folder)
        fixture.scratch.activeTab?.retry()
        let pane = try await fixture.started()
        #expect(pane.directory == gone)
        #expect(fixture.scratch.activeTab?.screen == .running)
    }

    @Test("A folder in the settings that is gone is not made; the default one is")
    func settingsFolderNotMade() async throws {
        let missing = "/missing/notes"
        let fixture = try await fixture(settings: ScratchSettings(folder: missing))
        fixture.scratch.show()
        let folder = URL(filePath: missing, directoryHint: .isDirectory)
        #expect(
            await eventually {
                fixture.scratch.activeTab?.screen == .didNotStart(.folderNotFound(folder, home: .homeDirectory))
            }
        )
        #expect(try await fixture.harness.files.kind(of: folder) == nil)
    }

    @Test("Without the settings of a clean start the agent does not start, and a project's agent does")
    func cleanSettingsNotWritten() async throws {
        let fixture = try await fixture(cleanSettings: nil)
        fixture.scratch.show()
        #expect(await eventually { fixture.scratch.activeTab?.screen == .didNotStart(.hooksUnavailable) })
        #expect(fixture.scratch.activeTab?.pane?.command == nil)

        let tab = fixture.project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        #expect(try #require(pane.command?.command).contains("/hooks.json"))
    }

    @Test("An exit code of 0, often the login wrapper's, is not told as the program's")
    func exitReason() {
        #expect(ScratchStartFailure.exited(code: 0).reason == "exited")
        #expect(ScratchStartFailure.exited(code: 3).reason == "exited with code 3")
    }

    @Test("A process that ends before the agent reports did not start; after that the session ended")
    func exits() async throws {
        let fixture = try await fixture()
        let early = try await fixture.openWindow()
        #expect(early.isStarting)
        fixture.scratch.paneExited(early, code: 1)
        #expect(fixture.scratch.activeTab?.screen == .didNotStart(.exited(code: 1)))
        #expect(fixture.scratch.activeTab?.screen != .ended)
        // Its last screen stays with the pane.
        #expect(fixture.scratch.activeTab?.pane === early)

        fixture.scratch.activeTab?.retry()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane?.command != nil && fixture.scratch.activeTab?.pane !== early
            }
        )
        let pane = try #require(fixture.scratch.activeTab?.pane)
        #expect(fixture.scratch.activeTab?.screen == .running)
        try fixture.sessionStarted()
        #expect(!pane.isStarting)
        fixture.scratch.paneExited(pane, code: 0)
        #expect(fixture.scratch.activeTab?.screen == .ended)
    }

    @Test("A code of 0 after the start is a quiet exit: the idle dot, the word, no notice, no dot on the rail")
    func quietExit() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        try fixture.sessionStarted()
        try fixture.post(Hook.prompt(pane.sessionID))
        fixture.scratch.hide()
        fixture.app.appWindows.isActive = false

        fixture.scratch.paneExited(pane, code: 0)
        #expect(fixture.scratch.activeTab?.screen == .ended)
        #expect(fixture.scratch.status == .idle)
        #expect(fixture.scratch.activeTab?.statusWord == "exited")
        #expect(fixture.scratch.unseenEvent == nil)
        #expect(!stackHolds(fixture))
    }

    @Test("Another code is a failure: the red status, and the event on the rail")
    func failedExit() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        try fixture.sessionStarted()
        try fixture.post(Hook.prompt(pane.sessionID))
        fixture.scratch.hide()

        fixture.scratch.paneExited(pane, code: 1)
        #expect(fixture.scratch.activeTab?.screen == .ended)
        #expect(fixture.scratch.status == .exited(code: 1))
        #expect(fixture.scratch.status.isFailure)
        #expect(fixture.scratch.activeTab?.statusWord == "exited")
        #expect(fixture.scratch.unseenEvent == .error)
    }

    @Test("A process that ends during the start did not start, with a code of 0 too")
    func exitDuringStart() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        fixture.scratch.paneExited(pane, code: 0)
        #expect(fixture.scratch.activeTab?.screen == .didNotStart(.exited(code: 0)))
        #expect(fixture.scratch.status == .error)
    }

    @Test("After an exit Resume goes back to the conversation, and New session starts another, both in the same tab")
    func afterExit() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = try #require(pane.sessionID)
        try fixture.sessionStarted()
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        fixture.scratch.paneExited(pane, code: 0)

        fixture.scratch.activeTab?.resumeEnded()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane !== pane && fixture.scratch.activeTab?.pane?.command != nil
            }
        )
        let resumed = try #require(fixture.scratch.activeTab?.pane)
        #expect(resumed.sessionID == session)
        #expect(fixture.scratch.activeTab?.screen == .running)

        try fixture.sessionStarted()
        fixture.scratch.paneExited(resumed, code: 0)
        fixture.scratch.activeTab?.startNewSession()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane !== resumed && fixture.scratch.activeTab?.pane?.command != nil
            }
        )
        #expect(fixture.scratch.activeTab?.pane?.sessionID != session)
        #expect(fixture.app.stateKeeper.snapshot().scratch?.sessions.map(\.id).contains(session) == true)
    }

    @Test(
        "Resume while the machine cannot tell whether the conversation is there keeps it and says so; Try again resumes it"
    )
    func resumeWithoutConnection() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = try #require(pane.sessionID)
        try fixture.sessionStarted()
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        fixture.scratch.paneExited(pane, code: 0)
        fixture.harness.sessions.transcriptsUnknown.withLock { $0 = true }

        fixture.scratch.activeTab?.resumeEnded()
        #expect(await eventually { fixture.scratch.activeTab?.screen == .didNotStart(.notConnected) })
        #expect(ScratchStartFailure.notConnected.reason == "Not connected — couldn't check this conversation.")
        #expect(fixture.scratch.activeTab?.pane == nil)
        #expect(fixture.app.stateKeeper.snapshot().scratch?.sessions.map(\.id).contains(session) == true)

        fixture.harness.sessions.transcriptsUnknown.withLock { $0 = false }
        fixture.scratch.activeTab?.retry()
        #expect(await eventually { fixture.scratch.activeTab?.pane?.command != nil })
        #expect(fixture.scratch.activeTab?.pane?.sessionID == session)
    }

    @Test("Resume after the exit of a session that never got a prompt starts a new one")
    func resumeWithoutConversation() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = try #require(pane.sessionID)
        try fixture.sessionStarted()
        fixture.scratch.paneExited(pane, code: 0)

        fixture.scratch.activeTab?.resumeEnded()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane !== pane && fixture.scratch.activeTab?.pane?.command != nil
            }
        )
        #expect(fixture.scratch.activeTab?.pane?.sessionID != session)
    }

    @Test("Only what the settings can be behind sends the user to them")
    func failuresAboutSettings() {
        #expect(ScratchStartFailure.folderNotFound(Self.notes, home: .homeDirectory).isAboutSettings)
        #expect(ScratchStartFailure.exited(code: 1).isAboutSettings)
        #expect(!ScratchStartFailure.terminalRefused.isAboutSettings)
        #expect(!ScratchStartFailure.hooksUnavailable.isAboutSettings)
    }

    @Test("A terminal the system refused shows as did not start")
    func terminalRefused() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        fixture.scratch.paneDidNotStart(pane)
        #expect(fixture.scratch.activeTab?.screen == .didNotStart(.terminalRefused))
        fixture.scratch.paneStarted(pane)
        #expect(fixture.scratch.activeTab?.screen == .running)
    }

    @Test("Shown again, the window looks again for a program that was not found")
    func missingProgramLooksAgain() async throws {
        let fixture = try await fixture()
        fixture.harness.locator.missing.withLock { $0 = true }
        fixture.scratch.show()
        #expect(await eventually { fixture.scratch.activeTab?.pane?.launch.unready != nil })
        let first = fixture.scratch.activeTab?.pane
        fixture.scratch.hide()

        fixture.harness.locator.missing.withLock { $0 = false }
        fixture.scratch.show()
        #expect(
            await eventually {
                fixture.scratch.activeTab?.pane !== first && fixture.scratch.activeTab?.pane?.launch.unready == nil
            }
        )
    }

    @Test("A program not found shows its own state, and choosing it starts the agent")
    func agentMissing() async throws {
        let fixture = try await fixture()
        fixture.harness.locator.missing.withLock { $0 = true }
        fixture.scratch.show()
        #expect(
            await eventually {
                if case .agentUnready = fixture.scratch.activeTab?.screen { true } else { false }
            }
        )
        #expect(fixture.scratch.status == .error)
        #expect(fixture.scratch.activeTab?.statusWord == "not found")
        fixture.harness.locator.missing.withLock { $0 = false }
        await fixture.app.useAgent(.claude, at: "/bin/claude")
        _ = try await fixture.started()
        #expect(fixture.scratch.activeTab?.screen == .running)
    }

    // MARK: - Status

    @Test("A session in Stop with nothing to wait for ends its wait after the wake grace")
    func wakeGrace() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        fixture.app.appWindows.isActive = false
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.monitor(session, id: "m1", timeoutMs: 600_000))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        #expect(pane.status == .waiting(agents: 0))
        #expect(await eventually { pane.status == .done })
        #expect(await eventually { fixture.harness.notifier.posted.withLock { $0.map(\.body) } == ["Finished"] })
    }

    @Test("A background task past its deadline ends the wait")
    func taskDeadline() async throws {
        let fixture = try await fixture()
        let clock = fixture.harness.clock.stop()
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.monitor(session, id: "m1", timeoutMs: 600_000), at: clock.date)
        try fixture.post(Hook.stop(session, tasks: Hook.shells(["m1"])))
        #expect(pane.statusWord == "waiting · 1 monitor")
        clock.date += 700
        #expect(await eventually { pane.status == .done })
        #expect(await eventually { await fixture.harness.hostAwake()?.agents == 0 })
    }

    @Test("A background shell found to serve is not waited for, and the turn ends")
    func serverShell() async throws {
        let fixture = try await fixture()
        fixture.harness.serverProbe.serving.withLock { $0 = ["make"] }
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        try fixture.post(Hook.prompt(session))
        #expect(await fixture.harness.list([AgentPresence(pid: 4242, sessionID: try #require(session))]))
        #expect(await eventually { pane.processID == 4242 })
        try fixture.post(Hook.stop(session, tasks: Hook.shells(["b1"])))
        #expect(await eventually { pane.status == .done })
    }

    @Test("The registry reaches the window: its process and an Esc nothing reports")
    func registry() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = try #require(pane.sessionID)
        try fixture.sessionStarted()
        try fixture.post(Hook.prompt(session))
        #expect(
            await fixture.harness.list([
                AgentPresence(
                    pid: 4242,
                    sessionID: session,
                    status: .idle,
                    statusUpdatedAt: Date().addingTimeInterval(5)
                )
            ])
        )
        #expect(await eventually { pane.processID == 4242 })
        #expect(await eventually { pane.status == .idle })
    }

    @Test("Quit counts a busy agent of the window; an idle one no")
    func busyPlaces() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        try fixture.sessionStarted()
        try fixture.post(Hook.stop(session, tasks: "[]"))
        #expect(fixture.app.busyPlaces.isEmpty)
        #expect(fixture.scratch.activeTab?.isBusy == false)
        try fixture.post(Hook.prompt(session))
        let place = try #require(fixture.app.busyPlaces.first)
        #expect(place.kind == .scratch)
        #expect(place.agents == 1)
        #expect(place.status == .working)
        #expect(fixture.scratch.activeTab?.isBusy == true)
        #expect(fixture.app.shouldConfirmQuit)
        // The Scratch agent works on this Mac: it keeps the Mac awake as any other there.
        #expect(await eventually { await fixture.harness.hostAwake()?.agents == 1 })
    }

    // MARK: - Notices

    private func stackHolds(_ fixture: Fixture) -> Bool {
        fixture.app.noticeCenter.stack(in: .project(fixture.window.id)).contains { $0.source.isScratch }
    }

    @Test("No notice while the window shows; one when it is hidden, which showing it takes back")
    func notices() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        await fixture.harness.noticesTold()
        #expect(!stackHolds(fixture))
        #expect(fixture.scratch.unseenEvent == nil)

        fixture.scratch.hide()
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        await fixture.harness.noticesTold()
        #expect(stackHolds(fixture))
        #expect(fixture.scratch.unseenEvent == .done)
        let notice = try #require(
            fixture.app.noticeCenter.stack(in: .project(fixture.window.id)).first { $0.source.isScratch }
        )
        let tab = try #require(fixture.scratch.activeTab)
        #expect(notice.source.tab == tab.id)
        #expect(notice.source.projectName == "Scratch")
        #expect(notice.source.tabTitle == fixture.scratch.title(of: tab))

        fixture.scratch.show()
        #expect(!stackHolds(fixture))
        #expect(fixture.scratch.unseenEvent == nil)
        #expect(await eventually { fixture.harness.notifier.cleared.withLock { $0.contains(tab.id.uuidString) } })
    }

    @Test("In the background the agent posts a banner, whose click brings the window forward")
    func bannerOpensWindow() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        fixture.scratch.hide()
        fixture.app.appWindows.isActive = false
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        #expect(await eventually { fixture.harness.notifier.posted.withLock { !$0.isEmpty } })
        let banner = try #require(fixture.harness.notifier.posted.withLock { $0.first })
        #expect(banner.tabID == fixture.scratch.activeTab?.id.uuidString)
        #expect(banner.title == "Scratch · How do I flush the DNS cache?")

        fixture.app.appWindows.isActive = true
        fixture.app.open(BannerNotification.Activation(tabID: banner.tabID, notice: banner.notice))
        #expect(fixture.scratch.isShown)
        #expect(fixture.scratch.wantsKeyboard)
    }

    @Test("A banner of a Drakkar whose window had no tabs shows the window too")
    func bannerOfEarlierRun() async throws {
        let fixture = try await fixture()
        fixture.app.open(BannerNotification.Activation(tabID: NoticeSource.scratchTab.uuidString, notice: UUID()))
        #expect(fixture.scratch.isShown)
        _ = try await fixture.started()
    }

    @Test("Go to on a notice shows the window, without a project window too")
    func goToNotice() async throws {
        let fixture = try await fixture()
        let pane = try await fixture.openWindow()
        let session = pane.sessionID
        fixture.scratch.hide()
        try fixture.post(Hook.prompt(session))
        try fixture.post(Hook.stop(session, tasks: "[]"))
        await fixture.harness.noticesTold()
        let notice = try #require(
            fixture.app.noticeCenter.stack(in: .project(fixture.window.id)).first { $0.source.isScratch }
        )
        fixture.app.goToTab(of: notice)
        #expect(fixture.scratch.isShown)

        fixture.scratch.hide()
        fixture.app.appWindows.closeWindow(fixture.window)
        fixture.app.showTab(id: NoticeSource.scratchTab.uuidString)
        #expect(fixture.scratch.isShown)
    }

    @Test("A resumed session's old news makes no notice until it works")
    func quietAfterResume() async throws {
        let resumed = "0e4a1c8f-9bcd-4ad1-8cf5-7d8e9fa0b1c2"
        let saved = state(on: resumed, sessions: [record(resumed)])
        let fixture = try await fixture(saved: saved)
        let pane = try await fixture.openWindow()
        fixture.scratch.hide()
        fixture.app.appWindows.isActive = false
        try fixture.post(Hook.permission(resumed))
        #expect(pane.status == .needsYou)
        #expect(fixture.scratch.unseenEvent == nil)
        #expect(fixture.harness.notifier.posted.withLock { $0.isEmpty })
    }

    // MARK: - The hook server

    @Test("Restart listening counts Scratch's agent among those that keep the old address")
    func restartListening() async throws {
        let fixture = try await fixture()
        _ = try await fixture.openWindow()
        await fixture.app.hookListening.restartListening()
        let told = fixture.app.noticeCenter.stacks.values.joined().contains { notice in
            if case .hookServer(.listeningAgain) = notice.content { true } else { false }
        }
        #expect(told)
    }
}

/// Hook inputs as Claude Code writes them.
private enum Hook {
    private static func common(_ session: String?) -> String {
        #""session_id":"\#(session ?? "2a6c3ea1-bdef-4cf3-8e17-9fa0b1c2d3e4")","transcript_path":"/tmp/s.jsonl","cwd":"/tmp","permission_mode":"default""#
    }

    static func prompt(_ session: String?) -> String {
        #"{"hook_event_name":"UserPromptSubmit",\#(common(session)),"prompt":"How do I flush the DNS cache?"}"#
    }

    static func stop(_ session: String?, tasks: String) -> String {
        #"{"hook_event_name":"Stop",\#(common(session)),"stop_hook_active":false,"#
            + #""last_assistant_message":"Done.","background_tasks":\#(tasks),"session_crons":[]}"#
    }

    static func permission(_ session: String?) -> String {
        #"{"hook_event_name":"PermissionRequest",\#(common(session)),"tool_name":"Bash","#
            + #""tool_input":{"command":"ls"}}"#
    }

    /// The agent's `PostToolUse` of a `Monitor` call that follows a log as task `id`.
    static func monitor(_ session: String?, id: String, timeoutMs: Int) -> String {
        #"{"hook_event_name":"PostToolUse",\#(common(session)),"tool_name":"Monitor","#
            + #""tool_input":{"command":"tail -f app.log","description":"app log","timeout_ms":\#(timeoutMs)},"#
            + #""tool_response":{"taskId":"\#(id)","timeoutMs":\#(timeoutMs),"persistent":false}}"#
    }

    /// The `background_tasks` entries of the shells `ids`, all running.
    static func shells(_ ids: [String]) -> String {
        let entries = ids.map {
            #"{"id":"\#($0)","type":"shell","status":"running","description":"Task \#($0)","command":"make"}"#
        }
        return "[" + entries.joined(separator: ",") + "]"
    }
}

/// The Scratch window as a test has it.
private final class FakeScratchWindow: ScratchWindowDelegate {
    var holdsWindow = false
    var isOnActiveDesktop = true
}

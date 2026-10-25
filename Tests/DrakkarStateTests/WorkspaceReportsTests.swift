import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The reports of the workspaces an agent created with `create_workspaces`: kept when a child's work
/// ends, handed to the agent's waiting `Stop` hook, told at the start of a resumed session and shown by
/// `workspace_status`.
@MainActor
@Suite("Workspace reports", .timeLimit(.minutes(1)))
struct WorkspaceReportsTests {
    /// A claude tab on the main checkout, its agent working on session `s1`.
    private struct Creator {
        let harness: Harness
        let project: ProjectStore
        let tab: TabModel
        let pane: PaneModel

        var store: AppStore { harness.store }

        func send(
            _ name: HookEvent.Name,
            session: String = "s1",
            source: String? = nil,
            reason: String? = nil,
            message: String? = nil,
            error: String? = nil,
            to pane: PaneModel? = nil
        ) {
            store.handle(
                HookEvent(
                    name: name,
                    sessionID: session,
                    agentID: (pane ?? self.pane).agentID,
                    toolName: name == .permissionRequest ? "Bash" : nil,
                    error: error,
                    errorDetails: error.map { "\($0) details" },
                    source: source,
                    reason: reason,
                    lastAssistantMessage: message
                )
            )
        }

        /// Starts the wait of the creator's `Stop` hook, once it is held.
        func waitForReports() async -> Task<WorkspaceReportAnswer?, Never> {
            let wait = Task { await store.waitForReports(ofAgent: pane.agentID) }
            #expect(await eventually { store.reportWaits[pane.id] != nil })
            return wait
        }

        /// The text of `answer`, written to the hook as the server writes it.
        func sent(_ answer: WorkspaceReportAnswer?) -> String? {
            answer?.settle(true)
            return answer?.text
        }
    }

    private func creator() async throws -> Creator {
        let harness = Harness()
        let project = await harness.open()
        let tab = project.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        harness.store.handle(HookEvent(name: .sessionStart, sessionID: "s1", agentID: pane.agentID))
        harness.store.isActive = false
        let creator = Creator(harness: harness, project: project, tab: tab, pane: pane)
        creator.send(.userPromptSubmit, source: "user")
        return creator
    }

    /// A child workspace's agent, working on its task, and the workspace's name in Drakkar's tools.
    private struct Child {
        let pane: PaneModel
        let name: String
    }

    /// Has the creator make child `name` and returns its agent.
    private func child(of creator: Creator, name: String = "form") async throws -> Child {
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": .string("Build the \(name)"), "name": .string(name), "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creatingWorkspaces.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let pane = try #require(creator.project.tabs(for: workspace).first?.agentPane)
        creator.send(.userPromptSubmit, session: "child-\(name)", source: "user", to: pane)
        return Child(pane: pane, name: creator.project.toolName(of: workspace))
    }

    private func report(_ text: String) -> String {
        WorkspaceReport.lead + "\n\n" + text
    }

    @Test("The waiting Stop hook gets the child's last message once it finishes, and nothing more after it")
    func childFinishWakes() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(.stop, session: "child-form", message: "Form built.\n\nAll 12 tests pass.", to: child.pane)
        #expect(
            creator.sent(await wait.value)
                == report("Workspace \(child.name) finished:\nForm built.\n\nAll 12 tests pass.")
        )
        // Delivered: the next Stop, with nothing holding the creator, is answered at once with nothing.
        #expect(creator.sent(await creator.store.waitForReports(ofAgent: creator.pane.agentID)) == nil)
    }

    @Test("A child that waits for the user has not finished: nothing is delivered until it does")
    func needsYouIsNotFinished() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(.permissionRequest, session: "child-form", to: form.pane)
        #expect(form.pane.displayStatus == .needsYou)
        creator.send(.stop, session: "child-search", message: "Search works.", to: search.pane)
        // Search's report comes from a count that saw form's question too: that did not end form's work.
        #expect(creator.sent(await wait.value) == report("Workspace \(search.name) finished:\nSearch works."))
        #expect(creator.store.workspaceReports.count == 1)

        let next = await creator.waitForReports()
        creator.send(.stop, session: "child-form", message: "Done after asking.", to: form.pane)
        #expect(creator.sent(await next.value) == report("Workspace \(form.name) finished:\nDone after asking."))
    }

    @Test("A child that ends in error reports its last message and what failed")
    func failureOutcome() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()

        creator.send(.stopFailure, session: "child-form", message: "Half done.", error: "rate_limit", to: child.pane)
        #expect(
            creator.sent(await wait.value)
                == report("Workspace \(child.name) ended in error:\nHalf done.\n\nError: rate_limit details")
        )
        let entry = try #require(creator.store.workspaceReports.values.first)
        #expect(entry.report.outcome == .error)
    }

    @Test("Reports that came while the creator worked go out together at its Stop, oldest first, once")
    func batched() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop, session: "child-search", message: "Search works.", to: search.pane)
        #expect(await eventually { creator.store.workspaceReports.count == 1 })
        creator.send(.stop, session: "child-form", message: "Form built.", to: form.pane)
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })

        creator.send(.stop)
        let text = creator.sent(await creator.store.waitForReports(ofAgent: creator.pane.agentID))
        #expect(
            text
                == report(
                    "Workspace \(search.name) finished:\nSearch works.\n\nWorkspace \(form.name) finished:\nForm built."
                )
        )
        #expect(creator.sent(await creator.store.waitForReports(ofAgent: creator.pane.agentID)) == nil)
    }

    @Test("The creator's next prompt ends its wait with nothing; the report waits for the next Stop")
    func newTurnEndsWait() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.userPromptSubmit, source: "user")
        #expect(creator.sent(await wait.value) == nil)
        #expect(creator.store.reportWaits.isEmpty)

        creator.send(.stop, session: "child-form", message: "Form built.", to: child.pane)
        #expect(await eventually { creator.store.workspaceReports.count == 1 })
        creator.send(.stop)
        #expect(
            creator.sent(await creator.store.waitForReports(ofAgent: creator.pane.agentID))
                == report("Workspace \(child.name) finished:\nForm built.")
        )
    }

    @Test("A second wait of the same agent ends the first with nothing")
    func newWaitEndsOld() async throws {
        let creator = try await creator()
        _ = try await child(of: creator)
        creator.send(.stop)
        let first = await creator.waitForReports()
        let second = Task { await creator.store.waitForReports(ofAgent: creator.pane.agentID) }
        #expect(creator.sent(await first.value) == nil)
        #expect(await eventually { creator.store.reportWaits[creator.pane.id] != nil })
        second.cancel()
        #expect(creator.sent(await second.value) == nil)
        #expect(await eventually { creator.store.reportWaits.isEmpty })
    }

    @Test("After /clear the reports reach the creator's new session: by its wait, or as missed at its start")
    func followsClear() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        creator.send(.sessionEnd, reason: "clear")
        creator.send(.sessionStart, session: "s2", source: "clear")
        #expect(creator.pane.sessionID == "s2")
        let wait = await creator.waitForReports()
        creator.send(.stop, session: "child-form", message: "Form built.", to: form.pane)
        #expect(creator.sent(await wait.value) == report("Workspace \(form.name) finished:\nForm built."))

        // Search finishes while the creator works; a /clear then starts a session that gets it.
        creator.send(.userPromptSubmit, session: "s2", source: "user")
        creator.send(.stop, session: "child-search", message: "Search works.", to: search.pane)
        #expect(await eventually { creator.store.workspaceReports.values.contains { $0.delivery == .pending } })
        let context = await creator.store.sessionStartContext(
            forAgent: creator.pane.agentID,
            event: .sessionStart,
            session: "s3",
            source: "clear"
        )
        #expect(context == report("Workspace \(search.name) finished:\nSearch works."))
        #expect(await eventually { creator.store.workspaceReports.values.allSatisfy { $0.delivered } })
    }

    @Test("A creator resumed in a new pane after its tab closed gets the reports it missed at its session's start")
    func missedWhileClosed() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        creator.project.removeTab(creator.tab)
        creator.send(.stop, session: "child-form", message: "Form built.", to: child.pane)
        #expect(await eventually { creator.store.workspaceReports.count == 1 })

        let resumed = try #require(creator.project.newTab(.claude).agentPane)
        let startup = await creator.store.sessionStartContext(
            forAgent: resumed.agentID,
            event: .sessionStart,
            session: "s9",
            source: "startup"
        )
        #expect(startup == nil)
        let context = await creator.store.sessionStartContext(
            forAgent: resumed.agentID,
            event: .sessionStart,
            session: "s1",
            source: "resume"
        )
        #expect(context == report("Workspace \(child.name) finished:\nForm built."))
        // Given once.
        let again = await creator.store.sessionStartContext(
            forAgent: resumed.agentID,
            event: .sessionStart,
            session: "s1",
            source: "compact"
        )
        #expect(again == nil)
    }

    @Test(
        "workspace_status and list_workspaces show the last report as result; read by the creator, it counts as given"
    )
    func resultField() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        let broker = AgentWorkspaceBroker(app: creator.store)
        let before = await broker.call(
            tool: DrakkarMCPTools.workspaceStatus,
            arguments: ["workspace": .string(child.name)],
            agentID: creator.pane.agentID
        )
        #expect(!before.text.contains("\"result\""), "\(before.text)")

        creator.send(.stop, session: "child-form", message: "Form built.", to: child.pane)
        #expect(await eventually { creator.store.workspaceReports.count == 1 })
        let status = await broker.call(
            tool: DrakkarMCPTools.workspaceStatus,
            arguments: ["workspace": .string(child.name)],
            agentID: creator.pane.agentID
        )
        #expect(status.text.contains(#""result":{"outcome":"done","report":"Form built."}"#), "\(status.text)")
        let list = await broker.call(
            tool: DrakkarMCPTools.listWorkspaces,
            arguments: [:],
            agentID: creator.pane.agentID
        )
        #expect(list.text.contains(#""result":{"outcome":"done","report":"Form built."}"#), "\(list.text)")
        creator.send(.stop)
        #expect(creator.sent(await creator.store.waitForReports(ofAgent: creator.pane.agentID)) == nil)
    }

    @Test("A child whose claude comes up idle without ending a turn reports nothing; one whose tab is closed, its stop")
    func idleAndStopped() async throws {
        let creator = try await creator()
        let earlier = Set(creator.project.workspaces.map(\.path))
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.project.creatingWorkspaces.isEmpty })
        let workspace = try #require(creator.project.workspaces.first { !earlier.contains($0.path) })
        let tab = try #require(creator.project.tabs(for: workspace).first)
        let agent = try #require(tab.agentPane)
        // Up, and idle: as a restored claude, it never ended a turn.
        creator.send(.sessionStart, session: "child-form", to: agent)
        // The count that released the creator made the reports first.
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        #expect(creator.store.workspaceReports.isEmpty)

        creator.send(.userPromptSubmit, session: "child-form", source: "user", to: agent)
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        creator.project.removeTab(tab)
        #expect(await eventually { creator.store.workspaceReports.count == 1 })
        let entry = try #require(creator.store.workspaceReports.values.first)
        #expect(entry.report.outcome == .error)
        #expect(entry.report.text == AppStore.stoppedNote)
    }

    @Test("A child whose setup fails as it is created reports the end of the setup's output")
    func setupFailure() async throws {
        let creator = try await creator()
        creator.harness.worktrees.createSetup.withLock {
            $0 = .finished(ProcessResult(status: 2, stdout: Data(), stderr: Data("npm ERR! missing\n".utf8)))
        }
        let result = await AgentWorkspaceBroker(app: creator.store).call(
            tool: DrakkarMCPTools.createWorkspaces,
            arguments: ["tasks": [["task": "Build the form", "name": "form", "type": "feature"]]],
            agentID: creator.pane.agentID
        )
        #expect(!result.isError, "\(result.text)")
        #expect(await eventually { creator.store.workspaceReports.count == 1 })
        let entry = try #require(creator.store.workspaceReports.values.first)
        #expect(entry.report.outcome == .setupFailed)
        #expect(entry.report.text?.contains("npm ERR! missing") == true)
    }

    @Test("Closing a creator that waits only for its workspaces asks, names them, and keeps it on Keep running")
    func closeAsks() async throws {
        let creator = try await creator()
        let form = try await child(of: creator, name: "form")
        let search = try await child(of: creator, name: "search")
        creator.send(.stop)
        #expect(await eventually { creator.pane.holdingWorkspaces == 2 })
        #expect(await eventually { creator.pane.holdingNames.sorted() == [form.name, search.name].sorted() })
        #expect(creator.tab.isBusy)
        // Quit loses nothing of its own: the workspaces' agents count themselves.
        #expect(!creator.tab.closingInterrupts)

        creator.project.requestClose(creator.tab)
        guard case .close(let request) = creator.project.dialog else {
            Issue.record("expected the close dialog, got \(String(describing: creator.project.dialog))")
            return
        }
        #expect(request.tabIDs == [creator.tab.id])
        creator.project.answerClose(.keepRunning)
        #expect(creator.project.tabs.contains { $0 === creator.tab })
        #expect(!creator.project.openTabs.contains { $0 === creator.tab })
    }

    @Test("Reports whose answer never went out stay for the next Stop and the session's start")
    func answerNotSent() async throws {
        let creator = try await creator()
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, session: "child-form", message: "Form built.", to: child.pane)
        let answer = try #require(await wait.value)
        // On its way: no other request gets it meanwhile.
        #expect(creator.store.takeReports(for: creator.pane) == nil)

        answer.settle(false)
        #expect(await eventually { creator.store.workspaceReports.values.allSatisfy { $0.delivery == .pending } })
        let context = await creator.store.sessionStartContext(
            forAgent: creator.pane.agentID,
            event: .sessionStart,
            session: "s1",
            source: "resume"
        )
        #expect(context == report("Workspace \(child.name) finished:\nForm built."))
    }

    @Test("Sent its last child's report, the creator waits until the wake makes it working, with no ring")
    func waitsForWake() async throws {
        let creator = try await creator()
        creator.store.agentWakeGrace = .seconds(60)
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, session: "child-form", message: "Form built.", to: child.pane)
        #expect(creator.sent(await wait.value) != nil)
        // The count that answered the wait kept the release from making it done.
        #expect(creator.pane.displayStatus == .waiting(agents: 0, workspaces: 1))
        #expect(creator.project.unseenEvent(of: creator.tab) == nil)

        creator.send(.userPromptSubmit, source: "system")
        #expect(await eventually { creator.pane.holdingWorkspaces == 0 })
        #expect(creator.pane.displayStatus == .working)
        #expect(creator.project.unseenEvent(of: creator.tab) == nil)
    }

    @Test("A wake that does not come leaves the creator done with a ring after the grace; one never sent at once")
    func wakeNeverComes() async throws {
        let creator = try await creator()
        creator.store.agentWakeGrace = .milliseconds(50)
        let child = try await child(of: creator)
        creator.send(.stop)
        let wait = await creator.waitForReports()
        creator.send(.stop, session: "child-form", message: "Form built.", to: child.pane)
        #expect(creator.sent(await wait.value) != nil)
        #expect(await eventually { creator.pane.displayStatus == .done })
        #expect(creator.project.unseenEvent(of: creator.tab) == .done)

        // The next turn's report never reaches the hook: the creator is done at once.
        creator.store.agentWakeGrace = .seconds(60)
        creator.send(.userPromptSubmit, source: "user")
        creator.send(.userPromptSubmit, session: "child-form", source: "user", to: child.pane)
        #expect(await eventually { creator.pane.holdingWorkspaces == 1 })
        creator.send(.stop)
        let again = await creator.waitForReports()
        creator.send(.stop, session: "child-form", message: "Form fixed.", to: child.pane)
        let answer = try #require(await again.value)
        answer.settle(false)
        #expect(await eventually { creator.pane.displayStatus == .done })
    }
}

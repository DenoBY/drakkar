import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarState

private typealias Taken = InboxPlanPoint.Taken

/// A report's only point and the agent `Start agent` put on it, with what a test drives that agent by.
@MainActor
struct PointAgent {
    let inbox: InboxStore
    let app: AppStore
    let report: UUID
    let project: ProjectStore
    let pane: PaneModel

    var taken: InboxPlanPoint.Taken? { inbox.item(report)?.planPoints.first?.taken }
    var tab: TabModel? { project.tab(of: pane) }

    /// Plays a hook of the agent; on its point's session unless told another, else on the one its pane launched.
    ///
    /// The point learns the session only when it follows the pane after the launch, and nothing makes that come
    /// before the first hook: a hook of another session would not reach the pane.
    func send(
        _ name: ClaudeHookEvent.Name,
        to other: PaneModel? = nil,
        session: String? = nil,
        source: String? = nil,
        reason: String? = nil,
        subagent: String? = nil,
        error: String? = nil
    ) {
        app.handle(
            ClaudeHookEvent(
                name: name,
                sessionID: session ?? taken?.sessionID ?? (other ?? pane).sessionID ?? "session",
                agentID: (other ?? pane).agentID,
                subagentID: subagent,
                error: error,
                source: source,
                reason: reason
            )
        )
    }

    /// Plays the start of a session and the prompt that sets the agent working.
    func starts() {
        send(.sessionStart, source: "startup")
        send(.userPromptSubmit)
    }

    /// Plays a turn that ends by itself.
    func finishes() async -> Bool {
        starts()
        send(.stop)
        return await arrives(at: .finished)
    }

    /// Tells the registry of `harness` the agent went idle, later than its last hook: what Esc looks like.
    ///
    /// - Returns: False when this Mac's host did not read it.
    func goesIdleInRegistry(of harness: Harness) async -> Bool {
        let session = pane.sessionID ?? "session"
        let later = Date().addingTimeInterval(1)
        return await harness.list([AgentPresence(pid: 7, sessionID: session, status: .idle, statusUpdatedAt: later)])
    }

    /// Waits until the following a hook asked for is over: a call still on its way would cover for a missing one.
    func settles() async -> Bool {
        await eventually { !inbox.followScheduled }
    }

    /// Waits for what the app's own calls make of the point; the test follows nothing itself.
    func arrives(at status: InboxPlanPoint.Taken.Status) async -> Bool {
        await eventually { taken?.status == status }
    }

    /// Waits for the app's own calls to free the point.
    func isFreed() async -> Bool {
        await eventually { taken == nil }
    }

    /// The status once the point followed, for what must stay as it is: nothing else would make that show.
    func followedStatus() async -> InboxPlanPoint.Taken.Status? {
        await inbox.followTakenPoints()
        return taken?.status
    }
}

/// What a test sees from inside the app's work, as it runs.
@MainActor
private final class Sighting {
    var taken: Taken?
    var hasLooked = false
    var tabCount: Int?
    var isTabClosed: Bool?
}

/// A project folder on disk with a setup from the repository, not allowed yet.
private func folderWithSetup() throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "drakkar-points-\(UUID().uuidString)", directoryHint: .isDirectory)
    let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"setup": "make up"}"#.utf8).write(to: folder.appending(path: "workspace.json"))
    return root
}

@MainActor
func report(_ fixture: AutomationsFixture, points: [String] = ["Fix the 500"]) async throws -> UUID {
    _ = await fixture.harness.open()
    fixture.inbox.screenOpened()
    let item = try fixture.item(
        .report(plan: points.map { InboxPlanPoint(title: $0, detail: "On export") }, startedTasks: []),
        projectPath: fixture.harness.root.path(percentEncoded: false)
    )
    await fixture.inbox.reload()
    return item.id
}

/// An agent started on a new report's point, its program found and its pane named by the point.
@MainActor
func agent(
    in place: InboxStartPlace,
    _ fixture: AutomationsFixture,
    waitsForCommand: Bool = true
) async throws -> PointAgent {
    let id = try await report(fixture)
    try await fixture.inbox.startAgent(id, point: 0, in: place)
    let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
    let paneID = try #require(fixture.inbox.item(id)?.planPoints.first?.taken?.paneID)
    let pane = try #require(project.pane(id: paneID, session: nil))
    if waitsForCommand { #expect(await eventually { pane.command != nil }) }
    return PointAgent(inbox: fixture.inbox, app: fixture.app, report: id, project: project, pane: pane)
}

/// Writes a report with one point for each title and reads it, on a real repository.
@MainActor
private func report(in disk: DiskWorkspaces, root: URL, points: [String] = ["Fix the 500"]) async throws -> UUID {
    let item = InboxItem(
        id: UUID(),
        automationID: UUID(),
        automationName: "Morning logs",
        projectPath: root.path(percentEncoded: false),
        createdAt: Date(),
        title: "Result",
        kind: .report(plan: points.map { InboxPlanPoint(title: $0) }, startedTasks: [])
    )
    let support = AppSupportFolder(url: disk.base.appending(path: "support", directoryHint: .isDirectory))
    try InboxFolder(folder: support.url).write(item)
    await disk.app.inbox.reload()
    return item.id
}

/// An agent started in a new workspace on a report's first point, on a real repository.
@MainActor
private func agentOnDisk(_ disk: DiskWorkspaces, project: ProjectStore, report id: UUID) async throws -> PointAgent {
    try await disk.app.inbox.startAgent(id, point: 0, in: .newWorkspace)
    let paneID = try #require(disk.app.inbox.item(id)?.planPoints.first?.taken?.paneID)
    let pane = try #require(project.pane(id: paneID, session: nil))
    #expect(await eventually { pane.command != nil })
    return PointAgent(inbox: disk.app.inbox, app: disk.app, report: id, project: project, pane: pane)
}

/// The agent of a point in the pane that took the id of its own, once its tab opened again.
@MainActor
private func reopened(_ agent: PointAgent) throws -> PointAgent {
    let pane = try #require(agent.project.pane(id: agent.pane.id, session: nil))
    return PointAgent(inbox: agent.inbox, app: agent.app, report: agent.report, project: agent.project, pane: pane)
}

/// Deletes `workspace` through the dialog and returns the notice's Undo.
@MainActor
private func delete(_ workspace: WorkspaceModel, in review: ReviewStore) async throws -> DeleteUndo {
    await review.finish.beginDelete(workspace)
    var choice = try review.deleteDialog().defaultChoice
    choice.confirmedLosingWork = true
    choice.deleteBranch = .force
    await review.finish.runDelete(choice: choice)
    guard case .deleted(_, _, _, _, let undo?) = review.notice else { throw CancellationError() }
    return undo
}

extension InboxStoreTests {
    // MARK: - Starting

    @Test("Start agent in main: a tab behind what the user sees, and pane and session kept before the agent starts")
    func startInMainCheckout() async throws {
        let fixture = try AutomationsFixture()
        let id = try await report(fixture)
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let shown = project.tabState.newTab(.shell)
        let held = Latch()
        fixture.harness.locator.pause.withLock { $0 = { await held.wait() } }

        try await fixture.inbox.startAgent(id, point: 0, in: .mainCheckout)

        let taken = try #require(fixture.inbox.item(id)?.planPoints.first?.taken)
        #expect(taken.place == .mainCheckout(branch: "main"))
        #expect(taken.hasAgent)
        #expect(taken.workspace == nil)
        #expect(taken.workspacePath == nil)
        #expect(taken.status == .working)
        #expect(project.workspaces.isEmpty)
        #expect(project.activeTabID == shown.id)
        let tab = try #require(project.mainTabs.first { $0 !== shown })
        #expect(tab.customTitle == "Fix the 500")
        let pane = try #require(tab.agentPane)
        #expect(taken.paneID == pane.id)
        // The agent is not started yet: only the point knows its session.
        #expect(pane.sessionID == nil)
        let session = try #require(taken.sessionID)
        #expect(session == session.lowercased())
        await fixture.inbox.writesEnded()
        #expect(fixture.folder.all().first { $0.id == id }?.planPoints.first?.taken == taken)

        held.open()
        #expect(await eventually { pane.command != nil })
        #expect(pane.sessionID == session)
        #expect(pane.command?.command?.contains(session) == true)
        #expect(pane.command?.command?.contains("Fix the 500") == true)
        #expect(project.activeTabID == shown.id)
    }

    @Test("Start agent in main names no branch on a detached HEAD")
    func startInMainDetached() async throws {
        let fixture = try AutomationsFixture(repository: FakeRepository(branch: nil))
        let agent = try await agent(in: .mainCheckout, fixture)
        #expect(agent.taken?.place == .mainCheckout(branch: nil))
    }

    @Test("Start agent in main names no branch in a folder of several repositories")
    func startInMainOfSeveralRepositories() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"], hasInbox: true)
        let root = await disk.open(disk.repo("ivroshe"))
        let id = try await report(in: disk, root: disk.repo("ivroshe"))
        try await disk.app.inbox.startAgent(id, point: 0, in: .mainCheckout)
        let taken = try #require(disk.app.inbox.item(id)?.planPoints.first?.taken)
        #expect(taken.place == .mainCheckout(branch: nil))
        #expect(root.workspaces.isEmpty)
        #expect(root.mainTabs.count == 1)
    }

    @Test("A second agent may start in a main checkout where one works: each point follows its own pane")
    func secondAgentInMain() async throws {
        let fixture = try AutomationsFixture()
        let id = try await report(fixture, points: ["One", "Two"])
        try await fixture.inbox.startAgent(id, point: 0, in: .mainCheckout)
        try await fixture.inbox.startAgent(id, point: 1, in: .mainCheckout)
        let plan = try #require(fixture.inbox.item(id)?.planPoints)
        #expect(plan[0].taken?.paneID != plan[1].taken?.paneID)
        #expect(plan[0].taken?.sessionID != plan[1].taken?.sessionID)
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        #expect(project.mainTabs.count == 2)
    }

    @Test("Start agent in a new workspace notes the workspace's place and, at once, its pane")
    func startInNewWorkspace() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        let taken = try #require(agent.taken)
        #expect(taken.place == .workspace(name: "fix-the-500"))
        #expect(taken.mainCheckout == nil)
        #expect(taken.status == .working)
        #expect(agent.project.workspaces.first?.path.path(percentEncoded: false) == taken.workspacePath)
        #expect(agent.pane.kind.isAgent)
        #expect(agent.pane.directory.path(percentEncoded: false) == taken.workspacePath)
    }

    // MARK: - An agent that goes on

    @Test("A fresh start stays Working past its session's start, and so do work and waiting")
    func freshStartStaysWorking() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(agent.pane.isStarting)
        #expect(await agent.followedStatus() == .working)
        agent.send(.sessionStart, source: "startup")
        // Idle underneath until its prompt comes: no Esc.
        #expect(agent.pane.status == .idle)
        #expect(agent.pane.isStarting)
        #expect(await agent.followedStatus() == .working)
        agent.send(.userPromptSubmit)
        #expect(await agent.followedStatus() == .working)
        agent.send(.subagentStart, subagent: "helper")
        agent.send(.stop)
        #expect(agent.pane.displayStatus.isWaiting)
        #expect(await agent.followedStatus() == .working)
    }

    @Test("Needs you and an error say Needs you, the end of a turn Agent finished, a new prompt Working")
    func statusFollowsAgent() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        agent.send(.permissionRequest)
        #expect(await agent.arrives(at: .needsYou))
        agent.send(.preToolUse)
        #expect(await agent.arrives(at: .working))
        agent.send(.stopFailure, error: "server_error")
        #expect(agent.pane.displayStatus == .error)
        #expect(await agent.arrives(at: .needsYou))
        agent.send(.userPromptSubmit)
        #expect(await agent.arrives(at: .working))
        agent.send(.stop)
        #expect(await agent.arrives(at: .finished))
        agent.send(.userPromptSubmit)
        #expect(await agent.arrives(at: .working))
    }

    @Test("The usage limit keeps the point Working: not finished, and nothing to answer before it starts over")
    func limitKeepsPoint() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        agent.send(.userPromptSubmit)
        #expect(await agent.arrives(at: .working))
        let reset = Date().addingTimeInterval(0.2)
        let usage = AgentUsage(fiveHour: AgentUsage.Limit(percent: 100, resetsAt: reset))
        agent.app.playUsage(usage, ofAgent: agent.pane.agentID)
        agent.send(.stopFailure, error: "rate_limit")
        #expect(agent.pane.displayStatus == .limit(resetsAt: reset))
        #expect(await agent.followedStatus() == .working)
        // The limit starts over: the agent is idle, but that is no Esc and nothing asks the user.
        #expect(await eventually { agent.pane.displayStatus == .idle })
        #expect(await agent.followedStatus() == .working)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await agent.followedStatus() == .working)
        agent.send(.userPromptSubmit)
        agent.send(.stop)
        #expect(await agent.arrives(at: .finished))
    }

    @Test("Agent not found says Needs you; Restart then starts the same prompt, Working")
    func agentNotFound() async throws {
        let fixture = try AutomationsFixture()
        fixture.harness.locator.missing.withLock { $0 = true }
        let agent = try await agent(in: .mainCheckout, fixture, waitsForCommand: false)
        #expect(await agent.arrives(at: .needsYou))
        #expect(agent.pane.displayStatus == .notFound)
        #expect(agent.taken != nil)

        fixture.harness.locator.missing.withLock { $0 = false }
        agent.project.panePrograms.restart(agent.pane)
        #expect(await agent.arrives(at: .working))
        #expect(await eventually { agent.pane.command?.command?.contains("Fix the 500") == true })
    }

    @Test("Esc: idle after work says Needs you once no end of turn came in time")
    func escapeSaysNeedsYou() async throws {
        let fixture = try AutomationsFixture(turns: .harness(wakeGrace: .milliseconds(50)))
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        #expect(await agent.arrives(at: .working))
        #expect(await agent.goesIdleInRegistry(of: fixture.harness))
        #expect(await eventually { agent.pane.displayStatus == .idle })
        #expect(await agent.arrives(at: .needsYou))
        #expect(agent.pane.idleSettle == nil)
    }

    @Test("A turn the registry ends before its Stop goes to Agent finished with no Needs you between")
    func endOfTurnThroughIdleSettle() async throws {
        let fixture = try AutomationsFixture(turns: .harness(wakeGrace: .seconds(60)))
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        #expect(await agent.goesIdleInRegistry(of: fixture.harness))
        #expect(await eventually { agent.pane.displayStatus == .idle })
        #expect(agent.pane.idleSettle != nil)
        #expect(await agent.followedStatus() == .working)
        agent.send(.stop)
        #expect(await agent.followedStatus() == .finished)
    }

    @Test("The status comes from the pane the point names, not from the first agent of its tab")
    func namedPaneOnly() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        let tab = try #require(agent.tab)
        let other = PaneModel(kind: .claude, directory: agent.project.main.path)
        tab.insert(other, at: .left, of: agent.pane.id)
        agent.project.panePrograms.launch(other, start: .new(sessionID: UUID()))
        #expect(await eventually { other.command != nil })
        #expect(tab.agentPane === other)
        agent.send(.sessionStart, to: other, session: other.hookSession, source: "startup")
        agent.send(.stop, to: other, session: other.hookSession)
        #expect(other.displayStatus == .done)
        #expect(await agent.followedStatus() == .working)
    }

    @Test("/clear keeps the pane and moves the point to the new session, which it keeps after the tab closed")
    func clearMovesSession() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        agent.send(.sessionEnd, reason: "clear")
        agent.send(.sessionStart, session: "cleared", source: "clear")
        #expect(agent.pane.sessionID == "cleared")
        #expect(agent.taken?.sessionID == "cleared")
        #expect(agent.taken?.paneID == agent.pane.id)
        #expect(await agent.followedStatus() == .finished)
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        await agent.inbox.writesEnded()
        #expect(await agent.followedStatus() == .finished)
        #expect(agent.taken?.sessionID == "cleared")
    }

    @Test("A resume of a session that runs elsewhere forks it: the point follows the fork")
    func forkMovesSession() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        let session = try #require(agent.taken?.sessionID)
        agent.project.panePrograms.paneExited(agent.pane, code: 0)
        fixture.harness.sessions.live.withLock { $0 = [AgentPresence(pid: 99, sessionID: session)] }
        agent.project.panePrograms.restart(agent.pane)
        #expect(await eventually { agent.pane.command?.command?.contains("--fork-session") == true })
        #expect(agent.pane.sessionID != session)
        #expect(agent.taken?.sessionID == agent.pane.sessionID)
    }

    @Test("A session moved: a point follows by its pane or its old session, unless another pane is on that one")
    func sessionMovedInPoint() {
        let pane = UUID()
        var byPane = InboxPlanPoint(title: "Fix", taken: Taken(project: "p", paneID: pane, sessionID: "old"))
        byPane.apply(.sessionMoved(pane: pane, from: nil, to: "new"), pathKey: { $0 })
        #expect(byPane.taken?.sessionID == "new")

        let restored = UUID()
        var bySession = InboxPlanPoint(title: "Fix", taken: Taken(project: "p", paneID: pane, sessionID: "old"))
        bySession.apply(.sessionMoved(pane: restored, from: "old", to: "new"), pathKey: { $0 })
        #expect(bySession.taken?.sessionID == "new")
        #expect(bySession.taken?.paneID == restored)

        var shared = InboxPlanPoint(title: "Fix", taken: Taken(project: "p", paneID: pane, sessionID: "old"))
        shared.apply(.sessionMoved(pane: restored, from: nil, to: "new"), pathKey: { $0 })
        #expect(shared.taken?.sessionID == "old")

        var other = InboxPlanPoint(title: "Fix", taken: Taken(project: "p", paneID: pane, sessionID: "old"))
        other.apply(.sessionMoved(pane: restored, from: "another", to: "new"), pathKey: { $0 })
        #expect(other.taken?.sessionID == "old")

        let backlog = Taken(project: "p", backlogTask: 3)
        var inBacklog = InboxPlanPoint(title: "Fix", taken: backlog)
        inBacklog.apply(.sessionMoved(pane: restored, from: "old", to: "new"), pathKey: { $0 })
        #expect(inBacklog.taken == backlog)
    }

    // MARK: - An agent's process that ended

    @Test("An exit under an open tab says Needs you, from Working or from Needs you; Restart follows the agent again")
    func exitThenRestart() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        #expect(await agent.arrives(at: .working))
        agent.project.panePrograms.paneExited(agent.pane, code: 0)
        #expect(await agent.arrives(at: .needsYou))
        #expect(agent.taken != nil)

        agent.project.panePrograms.restart(agent.pane)
        #expect(await eventually { agent.pane.command?.command?.contains("--resume") == true })
        #expect(await agent.followedStatus() == .needsYou)
        agent.send(.sessionStart, source: "resume")
        #expect(await agent.followedStatus() == .needsYou)
        agent.send(.userPromptSubmit)
        #expect(await agent.arrives(at: .working))
        agent.send(.permissionRequest)
        #expect(await agent.arrives(at: .needsYou))
        agent.project.panePrograms.paneExited(agent.pane, code: 1)
        #expect(await agent.followedStatus() == .needsYou)
        agent.project.panePrograms.restart(agent.pane)
        agent.send(.sessionStart, source: "resume")
        agent.send(.userPromptSubmit)
        agent.send(.stop)
        #expect(await agent.arrives(at: .finished))
    }

    @Test("An exit after Agent finished stays Agent finished, through Restart too, until the agent reports work")
    func finishedThenExitAndRestart() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        agent.project.panePrograms.paneExited(agent.pane, code: 0)
        #expect(await agent.followedStatus() == .finished)

        agent.project.panePrograms.restart(agent.pane)
        // Starting shows as working, and then it idles: neither is work.
        #expect(agent.pane.isStarting)
        #expect(agent.pane.displayStatus == .working)
        #expect(await agent.followedStatus() == .finished)
        #expect(await eventually { agent.pane.command?.command?.contains("--resume") == true })
        agent.send(.sessionStart, source: "resume")
        #expect(agent.pane.displayStatus == .idle)
        #expect(await agent.followedStatus() == .finished)
        agent.send(.userPromptSubmit)
        #expect(await agent.arrives(at: .working))
    }

    @Test("A resume of an agent the point still calls Working says Needs you while it comes up")
    func resumeFromWorking() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        #expect(await agent.arrives(at: .working))
        let session = try #require(agent.taken?.sessionID)
        agent.project.panePrograms.launch(agent.pane, start: .resume(sessionID: session))
        #expect(agent.pane.displayStatus == .working)
        #expect(await agent.arrives(at: .needsYou))
    }

    // MARK: - Closed projects and restored tabs

    @Test("Closing the project says Needs you at once and frees nothing; Agent finished stays")
    func closingProject() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        let session = try #require(agent.taken?.sessionID)
        #expect(await agent.settles())
        fixture.app.appWindows.closeProject(agent.project)
        #expect(fixture.app.appWindows.project(at: fixture.harness.root) == nil)
        #expect(await agent.arrives(at: .needsYou))
        #expect(agent.taken?.sessionID == session)
        #expect(await agent.followedStatus() == .needsYou)
    }

    @Test("Closing the project leaves Agent finished as it is")
    func closingProjectFinished() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        #expect(await agent.finishes())
        let was = agent.taken
        fixture.app.appWindows.closeProject(agent.project)
        #expect(await agent.followedStatus() == .finished)
        #expect(agent.taken == was)
    }

    @Test("A project closing, still in its window with no tabs left, frees nothing either")
    func closingProjectStillListed() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        agent.project.close()
        #expect(fixture.app.appWindows.project(at: fixture.harness.root) === agent.project)
        #expect(await agent.followedStatus() == .needsYou)
    }

    @Test("A project whose folder is gone says Needs you and frees nothing: its disk may be away")
    func folderGone() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        fixture.harness.files.add(fixture.harness.root, .file)
        #expect(await agent.followedStatus() == .needsYou)
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        #expect(await agent.followedStatus() == .needsYou)

        fixture.harness.files.add(fixture.harness.root, .folder)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken == nil)
    }

    @Test("Reopened project: `launch(.resume)` and SessionStart say nothing new; the agent's first work does")
    func reopenedProject() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        let session = try #require(agent.taken?.sessionID)
        fixture.app.appWindows.closeProject(agent.project)
        #expect(await agent.arrives(at: .needsYou))

        let project = await fixture.app.opened(fixture.harness.root, focus: false)
        let pane = try #require(project.mainTabs.first?.agentPane)
        #expect(pane !== agent.pane)
        #expect(pane.isQuietAfterRestore)
        #expect(pane.sessionID == session)
        #expect(await eventually { pane.command?.command?.contains("--resume \(session)") == true })
        #expect(await agent.followedStatus() == .needsYou)
        // The pane came back under a new id: the session found it.
        #expect(agent.taken?.paneID == pane.id)

        // What a point on disk may still say, as Drakkar quit with the agent working.
        let working = try #require(
            agent.taken.map { taken -> Taken in
                var working = taken
                working.status = .working
                return working
            }
        )
        agent.inbox.setTaken(working, point: 0, of: agent.report)
        agent.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID, source: "resume")
        )
        #expect(pane.displayStatus == .idle)
        #expect(await agent.arrives(at: .needsYou))
        #expect(await agent.followedStatus() == .needsYou)

        agent.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: pane.agentID))
        #expect(!pane.isQuietAfterRestore)
        #expect(await agent.arrives(at: .working))
    }

    @Test("Reopened project: Agent finished stays through a resumed session's old news, until it works")
    func reopenedProjectFinished() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        #expect(await agent.finishes())
        let session = try #require(agent.taken?.sessionID)
        fixture.app.appWindows.closeProject(agent.project)
        await Task.yield()
        #expect(await agent.followedStatus() == .finished)

        let project = await fixture.app.opened(fixture.harness.root, focus: false)
        let pane = try #require(project.mainTabs.first?.agentPane)
        #expect(pane.isQuietAfterRestore)
        #expect(await eventually { pane.command != nil })
        #expect(await agent.followedStatus() == .finished)
        agent.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID, source: "resume")
        )
        #expect(await agent.followedStatus() == .finished)
        agent.app.handle(ClaudeHookEvent(name: .permissionRequest, sessionID: session, agentID: pane.agentID))
        #expect(await agent.followedStatus() == .finished)
        agent.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: pane.agentID))
        #expect(await agent.arrives(at: .working))
    }

    @Test("While a project reads its saved tabs, its point stays: visible with no tabs is not a closed tab")
    func tabsNotRestoredYet() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .mainCheckout, fixture)
        agent.starts()
        fixture.app.appWindows.closeProject(agent.project)
        #expect(await agent.arrives(at: .needsYou))

        let sighting = Sighting()
        let inbox = fixture.inbox
        let app = fixture.app
        let root = fixture.harness.root
        let report = agent.report
        fixture.harness.worktrees.beforeList.withLock { hook in
            hook = {
                sighting.tabCount = app.appWindows.project(at: root)?.tabs.count
                await inbox.followTakenPoints()
                sighting.taken = inbox.item(report)?.planPoints.first?.taken
                sighting.hasLooked = true
            }
        }
        let project = await fixture.app.opened(root, focus: false)
        #expect(sighting.hasLooked)
        #expect(sighting.tabCount == 0)
        #expect(sighting.taken?.status == .needsYou)
        #expect(project.mainTabs.count == 1)
        #expect(agent.taken != nil)
    }

    // MARK: - Closing a tab or a pane

    @Test("Closing the tab of an agent that works frees the point at once")
    func closingTabFreesWorking() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        #expect(await agent.settles())
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        #expect(await agent.isFreed())
    }

    @Test("Closing the tab of a workspace's agent frees the point and leaves the workspace")
    func closingWorkspaceTabFrees() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        agent.starts()
        #expect(await agent.settles())
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        #expect(await agent.isFreed())
        #expect(agent.project.workspaces.count == 1)
    }

    @Test("Closing the pane of an agent that waits for the user frees the point, though another pane keeps the tab")
    func closingPaneFreesNeedsYou() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        agent.send(.permissionRequest)
        #expect(await agent.arrives(at: .needsYou))
        #expect(await agent.settles())
        let tab = try #require(agent.tab)
        tab.addRight(PaneModel(kind: .shell, directory: agent.project.main.path))
        agent.project.tabState.removePane(agent.pane, from: tab)
        #expect(await agent.isFreed())
        #expect(agent.project.tab(id: tab.id) != nil)
    }

    @Test("Closing the tab after Agent finished keeps the point, with its session")
    func closingFinishedTabKeeps() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        #expect(await agent.finishes())
        let was = agent.taken
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        #expect(await agent.followedStatus() == .finished)
        #expect(agent.taken == was)
    }

    @Test("A tab left running in the background is not closed: its point goes on following the agent")
    func keepRunningIsNotClosed() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .keepRunning)
        #expect(!tab.isOpen)
        #expect(await agent.followedStatus() == .working)
        agent.send(.stop)
        #expect(await agent.arrives(at: .finished))
    }

    @Test("A pane moved to another tab, which closes its own, is not closed")
    func movedPaneIsNotClosed() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        let source = try #require(agent.tab)
        let target = agent.project.tabState.newTab(.shell)
        #expect(agent.project.tabState.move(agent.pane, to: .tab(target.id)) === target)
        #expect(agent.project.tab(id: source.id) == nil)
        #expect(agent.taken != nil)
        #expect(await agent.followedStatus() == .working)
    }

    @Test("Open shell here took the agent's place: as for a closed pane")
    func shellInPlaceOfAgent() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        agent.project.panePrograms.paneExited(agent.pane, code: 0)
        #expect(await agent.arrives(at: .needsYou))
        agent.project.panePrograms.openShell(in: agent.pane)
        #expect(await agent.isFreed())
    }

    // MARK: - Before the agent starts

    @Test("A setup that waits for Allow says Needs you with no tab; Run starts the agent, Working")
    func setupWaitsForAllow() async throws {
        let fixture = try AutomationsFixture(root: try folderWithSetup())
        let id = try await report(fixture)
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        fixture.harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        try await fixture.inbox.startAgent(id, point: 0, in: .newWorkspace)

        let taken = try #require(fixture.inbox.item(id)?.planPoints.first?.taken)
        #expect(taken.status == .needsYou)
        #expect(taken.paneID == nil)
        let workspace = try #require(project.workspaces.first)
        #expect(project.tabState.tab(for: workspace) == nil)

        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        let pane = try #require(project.tabState.tab(for: workspace)?.agentPane)
        let followed = await eventually {
            let taken = fixture.inbox.item(id)?.planPoints.first?.taken
            return taken?.status == .working && taken?.paneID == pane.id
        }
        #expect(followed)
    }

    @Test("A setup allowed and running, with no tab yet: its agent has not started, so nothing is closed")
    func allowedSetupWithoutTab() async throws {
        let fixture = try AutomationsFixture(root: try folderWithSetup())
        let id = try await report(fixture)
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        fixture.harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        try await fixture.inbox.startAgent(id, point: 0, in: .newWorkspace)
        let workspace = try #require(project.workspaces.first)
        fixture.harness.worktrees.setupRunsUntilStopped.withLock { $0 = (command: "make up", output: "stopped") }
        let hash = try #require(project.setups.approval).hash
        let approved = Task { await project.setups.approveSetup(hash: hash) }
        // Running as the setup itself, not only marked: Stop setup before then would find nothing to stop, and the
        // endless setup would hold `approved` forever.
        let key = PathKey.normalized(workspace.path)
        #expect(
            await eventually {
                fixture.harness.worktrees.setupRuns.withLock { $0.map(PathKey.normalized).contains(key) }
            }
        )
        #expect(project.setups.runningSetup(at: workspace.path) != nil)
        #expect(project.creations.agentStage(of: workspace) == .agentStarted)
        #expect(project.tabState.tab(for: workspace) == nil)

        await fixture.inbox.followTakenPoints()
        #expect(fixture.inbox.item(id)?.planPoints.first?.taken?.status == .needsYou)

        await project.setups.stopSetup(at: workspace.path)
        await approved.value
        #expect(project.creations.agentStage(of: workspace) == .setupStopped)
        await fixture.inbox.followTakenPoints()
        #expect(fixture.inbox.item(id)?.planPoints.first?.taken?.status == .needsYou)
    }

    @Test("An agent still to start on its task holds the point, with no setup running and no tab; once gone, it frees")
    func taskWaitsToStart() async throws {
        let fixture = try AutomationsFixture()
        let id = try await report(fixture)
        try await fixture.inbox.startAgent(id, point: 0, in: .newWorkspace)
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let workspace = try #require(project.workspaces.first)
        let tab = try #require(project.tabState.tab(for: workspace))
        var taken = try #require(fixture.inbox.item(id)?.planPoints.first?.taken)
        taken.paneID = nil
        taken.sessionID = nil
        project.tabState.close(tab, answer: .stop)
        fixture.inbox.setTaken(taken, point: 0, of: id)
        project.creations.agentTasks[PathKey.normalized(workspace.path)] = AgentTask(
            prompt: "Fix the 500",
            title: "fix-the-500",
            workspace: workspace
        )
        await fixture.inbox.followTakenPoints()
        #expect(fixture.inbox.item(id)?.planPoints.first?.taken == taken)

        project.creations.agentTasks[PathKey.normalized(workspace.path)] = nil
        await fixture.inbox.followTakenPoints()
        #expect(fixture.inbox.item(id)?.planPoints.first?.taken == nil)
    }

    @Test("A setup that failed says Needs you, and closing the shell in its agent's place frees nothing")
    func setupFailed() async throws {
        let fixture = try AutomationsFixture()
        let id = try await report(fixture)
        fixture.harness.worktrees.createSetup.withLock {
            $0 = .finished(ProcessResult(status: 1, stderr: Data("no".utf8)))
        }
        try await fixture.inbox.startAgent(id, point: 0, in: .newWorkspace)
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        let workspace = try #require(project.workspaces.first)
        #expect(project.creations.agentStage(of: workspace) == .setupFailed)
        #expect(fixture.inbox.item(id)?.planPoints.first?.taken?.status == .needsYou)
        let shell = try #require(project.tabState.tab(for: workspace))
        #expect(shell.agentPane == nil)

        project.tabState.close(shell, answer: .stop)
        await fixture.inbox.followTakenPoints()
        #expect(fixture.inbox.item(id)?.planPoints.first?.taken?.status == .needsYou)
    }

    // MARK: - Done

    @Test("A point known to be merged stays, whatever its tab and project do")
    func mergedPointStays() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        agent.starts()
        let path = try #require(agent.taken?.workspacePath)
        fixture.inbox.record(
            .merged(
                workspace: PathKey.normalized(URL(filePath: path, directoryHint: .isDirectory)),
                commit: "c",
                at: Date()
            )
        )
        let was = try #require(agent.taken)
        #expect(was.isMerged)
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken == was)
        fixture.app.appWindows.closeProject(agent.project)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken == was)
    }

    @Test("A workspace merged while its point did not hear of it is Done, before its closed tab could free it")
    func mergedWorkspaceBeforeFreeing() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        agent.starts()
        let workspace = try #require(agent.project.workspaces.first)
        workspace.markMerged(tip: "abc")
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        #expect(await eventually { agent.taken?.isMerged == true })
        #expect(agent.taken != nil)
    }

    // MARK: - Deletes

    @Test("A row whose folder went missing: its live agent goes on; its pane closed, row and point stay until Forget")
    func missingRow() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let id = try await report(in: disk, root: disk.repo())
        let agent = try await agentOnDisk(disk, project: project, report: id)
        agent.starts()
        let workspace = try #require(project.workspaces.first)
        try FileManager.default.removeItem(at: workspace.path)
        await project.refreshGit()
        #expect(workspace.availability == .missing)
        #expect(await agent.followedStatus() == .working)

        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        #expect(await agent.followedStatus() == .needsYou)
        // Without a tab the row is kept for its point: Forget is what lets the point go.
        await project.refreshGit()
        #expect(project.workspaces.contains { $0 === workspace })

        await project.worktrees.forgetMissing(workspace)
        #expect(agent.taken == nil)
        await project.refreshGit()
        #expect(!project.workspaces.contains { $0.path == workspace.path })
    }

    @Test("While a Delete holds a workspace its point is left alone")
    func deleteHoldsPoint() async throws {
        let agent = try await agent(in: .newWorkspace, try AutomationsFixture())
        agent.starts()
        let workspace = try #require(agent.project.workspaces.first)
        let key = PathKey.normalized(workspace.path)
        agent.project.removals.finishingByUser.insert(key)
        let tab = try #require(agent.tab)
        agent.project.tabState.close(tab, answer: .stop)
        #expect(await agent.followedStatus() == .working)

        agent.project.removals.finishingByUser.remove(key)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken == nil)
    }

    @Test("An agent whose tab closed with its folder keeps its point; given back stopped, it says it ended")
    func retiredAgent() async throws {
        let working = try await agent(in: .newWorkspace, try AutomationsFixture())
        working.starts()
        let key = PathKey.normalized(try #require(working.project.workspaces.first?.path))
        let batch = UUID()
        working.project.tabState.retireTabs(at: [key], batch: batch)
        #expect(working.tab == nil)
        #expect(await working.followedStatus() == .working)
        working.project.tabState.restoreRetiredTabs(batch: batch, at: [key])
        let back = try reopened(working)
        #expect(back.pane.status == .stopped)
        #expect(await back.arrives(at: .needsYou))

        back.project.panePrograms.restart(back.pane)
        back.send(.sessionStart, source: "resume")
        back.send(.userPromptSubmit)
        back.send(.stop)
        #expect(await back.arrives(at: .finished))
        let again = UUID()
        back.project.tabState.retireTabs(at: [key], batch: again)
        back.project.tabState.restoreRetiredTabs(batch: again, at: [key])
        let last = try reopened(back)
        #expect(last.pane.status == .stopped)
        #expect(await last.followedStatus() == .finished)
    }

    @Test("A Delete in flight frees nothing and changes nothing; Undo brings the point back as Needs you")
    func deleteInFlightAndUndo() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let id = try await report(in: disk, root: disk.repo())
        let agent = try await agentOnDisk(disk, project: project, report: id)
        agent.starts()
        agent.send(.stop)
        #expect(await eventually { agent.taken?.status == .finished })
        agent.send(.userPromptSubmit)
        agent.send(.permissionRequest)
        #expect(await eventually { agent.taken?.status == .needsYou })
        agent.project.panePrograms.paneExited(agent.pane, code: 0)
        let was = try #require(agent.taken)
        let workspace = try #require(project.workspaces.first)

        let sighting = Sighting()
        let inbox = disk.app.inbox
        let pane = agent.pane
        let look = { @MainActor @Sendable in
            await inbox.followTakenPoints()
            sighting.taken = inbox.item(id)?.planPoints.first?.taken
            sighting.isTabClosed = project.tab(of: pane) == nil
        }
        disk.removals.beforeRemove.withLock { hook in
            hook = { _ in await look() }
        }
        let review = disk.center.store(for: project)
        let undo = try await delete(workspace, in: review)

        #expect(sighting.isTabClosed == true)
        #expect(sighting.taken == was)
        #expect(agent.taken == nil)
        #expect(agent.inbox.item(id)?.planPoints.first?.released?.batch == undo.batch)

        await review.finish.undoDelete(undo)
        #expect(agent.taken?.status == .needsYou)
        #expect(agent.taken?.workspacePath == was.workspacePath)
        let back = try reopened(agent)
        #expect(back.pane.status == .stopped)
        await agent.inbox.tick()
        #expect(agent.taken?.status == .needsYou)
        #expect(agent.taken?.paneID == agent.pane.id)
    }

    @Test("Undo of a Delete leaves Agent finished as it was, and its link goes on to the session")
    func undoAfterFinished() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let id = try await report(in: disk, root: disk.repo())
        let agent = try await agentOnDisk(disk, project: project, report: id)
        agent.starts()
        agent.send(.stop)
        #expect(await eventually { agent.taken?.status == .finished })
        let review = disk.center.store(for: project)
        let undo = try await delete(try #require(project.workspaces.first), in: review)
        #expect(agent.taken == nil)
        await review.finish.undoDelete(undo)
        #expect(agent.taken?.status == .finished)
        await agent.inbox.tick()
        #expect(agent.taken?.status == .finished)
    }

    @Test("While Undo of a Delete is on offer a point of that folder is left alone; once it ended, it is free")
    func undoableDeleteHoldsPoint() async throws {
        let disk = try await DiskWorkspaces(hasInbox: true)
        await disk.app.start(launchDirectory: nil)
        let project = await disk.open(disk.repo())
        let id = try await report(in: disk, root: disk.repo())
        let agent = try await agentOnDisk(disk, project: project, report: id)
        let was = try #require(agent.taken)
        let review = disk.center.store(for: project)
        agent.project.panePrograms.paneExited(agent.pane, code: 0)
        _ = try await delete(try #require(project.workspaces.first), in: review)
        #expect(agent.taken == nil)

        // As if the news of the Delete had not reached this point.
        agent.inbox.setTaken(was, point: 0, of: id)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken == was)

        await disk.app.workspaceTrash.trash.purgeWaiting()
        await agent.inbox.tick()
        #expect(agent.taken == nil)
    }

    // MARK: - Files

    @Test("A point written before these were kept reads as Working, on its place, with no pane or session")
    func oldFileReads() throws {
        let json = #"""
            {"title":"Fix",
             "taken":{"project":"billing","workspace":"ws-1","workspacePath":"/w/ws-1/","projectPath":"/p/"}}
            """#
        let point = try JSONDecoder().decode(InboxPlanPoint.self, from: Data(json.utf8))
        let taken = try #require(point.taken)
        #expect(taken.status == .working)
        #expect(taken.place == .workspace(name: "ws-1"))
        #expect(taken.paneID == nil)
        #expect(taken.sessionID == nil)
        #expect(taken.mainCheckout == nil)

        let backlog = #"{"title":"Fix","taken":{"project":"billing","backlogTask":3,"projectPath":"/p/"}}"#
        let inBacklog = try JSONDecoder().decode(InboxPlanPoint.self, from: Data(backlog.utf8))
        #expect(inBacklog.taken?.place == .backlog)
        #expect(inBacklog.taken?.hasAgent == false)
    }

    @Test("A status or pane this Drakkar can't read costs only itself; what it wrote reads back the same")
    func newFieldsRead() throws {
        let json = #"""
            {"title":"Fix",
             "taken":{"project":"billing","projectPath":"/p/","status":"dreaming","paneID":"not an id","mainCheckout":{}}}
            """#
        let point = try JSONDecoder().decode(InboxPlanPoint.self, from: Data(json.utf8))
        #expect(point.taken?.status == .working)
        #expect(point.taken?.paneID == nil)
        #expect(point.taken?.place == .mainCheckout(branch: nil))

        let taken = Taken(
            project: "billing",
            projectPath: "/p/",
            mainCheckout: Taken.MainCheckout(branch: "develop"),
            paneID: UUID(),
            sessionID: "session",
            status: .finished
        )
        let written = InboxPlanPoint(title: "Fix", taken: taken)
        let read = try JSONDecoder().decode(InboxPlanPoint.self, from: try JSONEncoder().encode(written))
        #expect(read.taken == taken)
        #expect(read.taken?.place == .mainCheckout(branch: "develop"))
    }

    @Test("An old point with its tab closed is free once its project is open; one with its tab open says Needs you")
    func oldPointFollows() async throws {
        let fixture = try AutomationsFixture()
        let id = try await report(fixture, points: ["Closed", "Open"])
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        try await fixture.inbox.startAgent(id, point: 0, in: .newWorkspace)
        try await fixture.inbox.startAgent(id, point: 1, in: .newWorkspace)
        func taken(_ index: Int) -> Taken? { fixture.inbox.item(id)?.planPoints[index].taken }
        func folder(_ taken: Taken?) throws -> URL {
            URL(filePath: try #require(taken?.workspacePath), directoryHint: .isDirectory)
        }
        let closedFolder = try folder(taken(0))
        let openFolder = try folder(taken(1))
        project.tabState.close(try #require(project.tabs.first { $0.workspacePath == closedFolder }), answer: .stop)
        let started = try #require(project.tabs.first { $0.workspacePath == openFolder }?.agentPane)
        #expect(await eventually { started.command != nil })
        let kept = try #require(started.sessionID)
        fixture.app.handle(
            ClaudeHookEvent(name: .sessionStart, sessionID: kept, agentID: started.agentID, source: "startup")
        )
        fixture.app.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: kept, agentID: started.agentID))

        // Drakkar comes back with the project's saved tabs, and points that name no pane or status.
        fixture.app.appWindows.closeProject(project)
        let reopened = await fixture.app.opened(fixture.harness.root, focus: false)
        let pane = try #require(reopened.tabs.first { $0.workspacePath == openFolder }?.agentPane)
        #expect(pane.isQuietAfterRestore)
        func old(_ folder: URL) -> Taken {
            Taken(
                project: reopened.project.name,
                workspace: folder.lastPathComponent,
                workspacePath: folder.path(percentEncoded: false),
                projectPath: fixture.harness.root.path(percentEncoded: false)
            )
        }
        fixture.inbox.setTaken(old(closedFolder), point: 0, of: id)
        fixture.inbox.setTaken(old(openFolder), point: 1, of: id)
        await fixture.inbox.followTakenPoints()

        #expect(taken(0) == nil)
        #expect(taken(1)?.status == .needsYou)
        #expect(taken(1)?.paneID == pane.id)
        #expect(taken(1)?.sessionID == kept)
    }

    @Test("A workspace merged long ago in an old file is Done, not free, though its tab is closed")
    func oldPointOfMergedWorkspace() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        let was = try #require(agent.taken)
        let workspace = try #require(agent.project.workspaces.first)
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        workspace.markMerged(tip: "abc")
        let old = Taken(
            project: was.project,
            workspace: was.workspace,
            workspacePath: was.workspacePath,
            projectPath: was.projectPath
        )
        agent.inbox.setTaken(old, point: 0, of: agent.report)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken?.isMerged == true)
    }

    @Test("A closed tab's point waits for the merge check under way, which can still say Done")
    func pointWaitsForMergeCheck() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        let workspace = try #require(agent.project.workspaces.first)
        #expect(await eventually { agent.project.removals.mergeCheckTask == nil })
        agent.project.removals.mergeCheckTask = Task {}
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken != nil)
        agent.project.removals.mergeCheckTask = nil
        workspace.markMerged(tip: "abc")
        await agent.inbox.followTakenPoints()
        #expect(agent.taken?.isMerged == true)
    }

    @Test("The end of a merge check frees the point it held")
    func mergeCheckEndFreesPoint() async throws {
        let fixture = try AutomationsFixture()
        let agent = try await agent(in: .newWorkspace, fixture)
        let workspace = try #require(agent.project.workspaces.first)
        #expect(await eventually { agent.project.removals.mergeCheckTask == nil })
        // The check asks this Mac's host, which this harness lacks, and would end at once: one under way stands in.
        agent.project.removals.mergeCheckTask = Task {}
        agent.project.tabState.close(try #require(agent.tab), answer: .stop)
        await agent.inbox.followTakenPoints()
        #expect(agent.taken != nil)
        // As a check's end does.
        agent.project.removals.mergeCheckTask = nil
        agent.project.removals.scheduleMergeChecks(after: [workspace])
        #expect(await agent.isFreed())
    }

    @Test("A project closed while it opens takes no agent: no tab, and the point stays free")
    func projectClosedWhileOpening() async throws {
        let fixture = try AutomationsFixture()
        let id = try await report(fixture)
        let root = fixture.harness.root
        fixture.app.appWindows.closeProject(try #require(fixture.app.appWindows.project(at: root)))

        let starting = Task { try await fixture.inbox.startAgent(id, point: 0, in: .mainCheckout) }
        // Yields, not a wait: the load must still be running when the project closes.
        while fixture.app.appWindows.project(at: root) == nil { await Task.yield() }
        let store = try #require(fixture.app.appWindows.project(at: root))
        #expect(store.tabState.layoutToRestore == nil && store.tabs.isEmpty)
        store.close()
        try await starting.value

        #expect(fixture.inbox.item(id)?.planPoints.first?.taken == nil)
        #expect(store.tabs.isEmpty)
    }

    @Test("Only a change is written: following a point that stays leaves its file alone")
    func onlyChangesAreSaved() async throws {
        let agent = try await agent(in: .mainCheckout, try AutomationsFixture())
        agent.starts()
        await agent.inbox.followTakenPoints()
        await agent.inbox.writesEnded()
        let file = try #require(agent.inbox.supportFolder).url
            .appending(path: "inbox", directoryHint: .isDirectory)
            .appending(path: "\(agent.report.uuidString.lowercased()).json", directoryHint: .notDirectory)
        let long = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: long], ofItemAtPath: file.path(percentEncoded: false))
        func written() throws -> Date? {
            try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.modificationDate]
                as? Date
        }

        await agent.inbox.followTakenPoints()
        await agent.inbox.tick()
        await agent.inbox.writesEnded()
        #expect(try written() == long)

        agent.send(.stop)
        #expect(await agent.arrives(at: .finished))
        await agent.inbox.writesEnded()
        #expect(try written() != long)
        await agent.inbox.reload()
        #expect(agent.taken?.status == .finished)
    }

    @Test("A point of the backlog stays out of all this")
    func backlogPointStaysOut() async throws {
        let fixture = try AutomationsFixture()
        let id = try await report(fixture)
        try await fixture.inbox.addToBacklog(id, point: 0)
        let was = try #require(fixture.inbox.item(id)?.planPoints.first?.taken)
        #expect(was.place == .backlog)
        await fixture.inbox.followTakenPoints()
        let project = try #require(fixture.app.appWindows.project(at: fixture.harness.root))
        fixture.app.appWindows.closeProject(project)
        await fixture.inbox.followTakenPoints()
        #expect(fixture.inbox.item(id)?.planPoints.first?.taken == was)
    }
}

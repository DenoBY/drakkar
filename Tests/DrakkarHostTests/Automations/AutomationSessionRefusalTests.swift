import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// Continue in terminal of a server's Inbox item: what the host checks right before the session starts, and the
/// reason it gives when it may not.
@Suite(.hangGuard)
struct AutomationSessionRefusalTests {
    /// A machine's engine with automations, its data folder, and an item whose run left a session.
    struct Machine {
        let temp: TempFolder
        let folder: URL
        let engine: HostEngine
        let automations: FileAutomationStore
        let alive: Flag

        static func start(alive: Bool = true) async throws -> Machine {
            let temp = try TempFolder()
            let folder = try temp.folder("support")
            let trash = try temp.folder("trash")
            let isAlive = Flag(alive)
            var parts = AutomationMoveTests.Machine.parts(folder: folder, trash: trash)
            parts.schedulerIsAlive = { isAlive.value }
            let host = InProcessHost(automations: parts)
            return Machine(temp: temp, folder: folder, engine: host.engine, automations: parts.store(), alive: isAlive)
        }

        var places: AutomationPlaces { AutomationPlaces(folder: folder) }

        /// An allowed automation, with an item of a run that left the session `session`.
        func item(session: String, running: Bool = false) async throws -> (Automation, InboxItem) {
            let automation = Automation(id: UUID(), name: "Night logs", schedule: .manual)
            _ = try await automations.create(automation, prompt: "Read the logs.")
            let run = AutomationRun(
                id: UUID(),
                automationID: automation.id,
                status: running ? .running : .done,
                startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                finishedAt: running ? nil : Date(timeIntervalSince1970: 1_700_000_060),
                sessionID: session
            )
            try AutomationRunStore(places: places, log: DrakkarLog.silent).write(run)
            let item = InboxItem(
                id: UUID(),
                automationID: automation.id,
                automationName: automation.name,
                runID: run.id,
                sessionID: session,
                createdAt: Date(timeIntervalSince1970: 1_700_000_060),
                title: "Two errors at night",
                kind: .report(plan: [], startedTasks: [])
            )
            try InboxFolder(places: places).write(item)
            return (automation, item)
        }

        /// Why the host refuses the session of `item` started with `start` for the pane of `agent`; `nil` when it
        /// does not.
        func refusal(of item: UUID, start: AgentStart, agent: String = UUID().uuidString) async -> HostError? {
            do throws(HostError) {
                _ = try await engine.launches.sessions.launch(item: item, start: start, agentID: agent)
                return nil
            } catch {
                return error
            }
        }
    }

    /// Whether the machine's scheduler lives, as the test sets it.
    final class Flag: Sendable {
        private let state: Mutex<Bool>

        init(_ value: Bool) {
            state = Mutex(value)
        }

        var value: Bool {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    private static func refused(_ reason: String) -> HostError {
        .automation(.refused(reason: reason))
    }

    @Test func aHostWithoutAutomationsHasNoSessionsOfThem() async throws {
        let engine = InProcessHost(role: .scheduler).engine
        await #expect(throws: HostError.refused(.notOnThisMachine)) {
            try await engine.launches.sessions.launch(
                item: UUID(),
                start: .resume(sessionID: "s"),
                agentID: UUID().uuidString
            )
        }
    }

    @Test func anItemNotOnThisMachineIsNotFound() async throws {
        let machine = try await Machine.start()
        #expect(await machine.refusal(of: UUID(), start: .resume(sessionID: "s")) == .notFound)
    }

    @Test func onlyThePanesIdNamesTheFolderOfItsFiles() async throws {
        let machine = try await Machine.start()
        let (_, item) = try await machine.item(session: "s-1")
        let refusal = await machine.refusal(of: item.id, start: .resume(sessionID: "s-1"), agent: "../../etc")
        #expect(refusal == Self.refused("This session can't be continued."))
    }

    @Test func anotherSessionOrANewOneIsNotTheRuns() async throws {
        let machine = try await Machine.start()
        let (_, item) = try await machine.item(session: "s-1")
        let other = await machine.refusal(of: item.id, start: .resume(sessionID: "s-2"))
        #expect(other == Self.refused("This run left no session to go on with."))
        let fresh = await machine.refusal(of: item.id, start: .new(sessionID: "s-1"))
        #expect(fresh == Self.refused("This run left no session to go on with."))
    }

    @Test func aRunStillUnderWayHoldsItsSessionWhileTheSchedulerLives() async throws {
        let machine = try await Machine.start()
        let (_, item) = try await machine.item(session: "s-1", running: true)
        let refusal = await machine.refusal(of: item.id, start: .resume(sessionID: "s-1"))
        #expect(refusal == Self.refused("Night logs is still running, so its agent can't go on in a terminal yet."))
        // A run whose scheduler is gone holds nothing: its record only says it ran.
        machine.alive.value = false
        #expect(await machine.refusal(of: item.id, start: .resume(sessionID: "s-1")) == nil)
    }

    @Test func anAnswerOnItsWayHoldsTheSession() async throws {
        let machine = try await Machine.start()
        let (_, item) = try await machine.item(session: "s-1")
        _ = try AutomationRequestFolder(places: machine.places, log: DrakkarLog.silent)
            .submit(.answer(itemID: item.id, label: "Fix it"), now: Date())
        let refusal = await machine.refusal(of: item.id, start: .resume(sessionID: "s-1"))
        #expect(refusal == Self.refused("Your answer is on its way to the agent, so it can't go on in a terminal."))
    }

    @Test func anAutomationGoneOrWaitingForAllowLetsNothingGoOn() async throws {
        let machine = try await Machine.start()
        let (automation, item) = try await machine.item(session: "s-1")
        let entry = try #require(await machine.automations.list().first)
        // Changed from outside: it waits for the user's Allow, and so does what its run left.
        try Data("Read every log.".utf8).write(
            to: machine.places.automation(entry.slug).appending(path: Automation.promptFileName)
        )
        let waits = await machine.refusal(of: item.id, start: .resume(sessionID: "s-1"))
        #expect(waits == Self.refused("\(automation.name) changed and waits for Allow, so its agent can't go on."))
        _ = try await machine.automations.delete(entry.slug)
        let gone = await machine.refusal(of: item.id, start: .resume(sessionID: "s-1"))
        #expect(gone == Self.refused("\(automation.name) is gone."))
    }

    @Test func aSessionThatMayGoOnGetsItsFilesInThePanesFolder() async throws {
        let machine = try await Machine.start()
        let (automation, item) = try await machine.item(session: "s-1")
        let agent = UUID()
        let launch = try await machine.engine.launches.sessions.launch(
            item: item.id,
            start: .resume(sessionID: "s-1"),
            agentID: agent.uuidString
        )
        #expect(launch.model == automation.model)
        #expect(launch.project == nil)
        let files = try #require(launch.files.read(as: ClaudeAutomationFiles.self))
        #expect(files.mcpConfig.path(percentEncoded: false).contains(agent.uuidString.lowercased()))
    }
}

#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Somebody who answers the agents' asks away from their terminals: a second client of the app's own engine.
final class ScenarioAnswerer {
    private(set) var asks: [PendingAsk] = []
    private(set) var closed: [PendingAsk.ID] = []
    private let client: HostClient
    private var isFollowing = false
    private var following: Task<Void, Never>?

    init(of engine: HostEngine) async throws {
        client = HostClient(
            identity: HostClient.Identity(
                build: AppBuild.build,
                client: ClientInfo(kind: .ios, id: "scenario-answerer", name: "Answerer"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory(as: .responder))
        following = Task { [weak self, client] in
            for await delivery in client.follow([.pendingAsks], afterLag: .fromSnapshots) { self?.take(delivery) }
        }
    }

    private func take(_ delivery: EventDelivery) {
        switch delivery {
        case .snapshot: isFollowing = true
        case .event(let event):
            switch event.body {
            case .askAppeared(let ask): asks.append(ask)
            case .askClosed: if let id = UUID(uuidString: event.key) { closed.append(id) }
            default: return
            }
        }
    }

    func requireFollowing() throws {
        try ScenarioCheckFailure.require(isFollowing, "the asks followed", got: "not yet")
    }

    func answer(_ answer: PendingAskAnswer, to ask: PendingAsk) async throws -> PendingAskOutcome {
        try await client.call(.agentAnswerAsk, PendingAskAnswerParams(id: ask.id, answer: answer))
    }

    func openAsk(about subject: String) throws -> PendingAsk {
        guard let ask = asks.last(where: { $0.subjectText == subject }), !closed.contains(ask.id) else {
            throw ScenarioCheckFailure(
                expected: "an open ask about “\(subject)”",
                actual: "\(asks.map(\.subjectText)), \(closed.count) closed"
            )
        }
        return ask
    }

    func requireClosed(_ ask: PendingAsk) throws {
        try ScenarioCheckFailure.requireEqual(closed.count { $0 == ask.id }, 1, "how often “\(ask.subjectText)” closed")
    }

    func leave() async {
        following?.cancel()
        await client.disconnect()
    }
}

extension PendingAsk {
    fileprivate var subjectText: String {
        switch content {
        case .permission(let permission):
            if case .command(let command) = permission.subject { command.text } else { permission.tool }
        case .plan(let plan): plan.text
        case .questions, .unknown: title
        }
    }
}

struct AnswerElsewhereStage {
    let s: ScenarioContext
    let window: NSWindow
    let project: ProjectStore
    let agent: PaneModel
    let tab: TabModel
    let answerer: ScenarioAnswerer

    init(_ s: ScenarioContext, window: NSWindow, project: ProjectStore, agent: PaneModel) async throws {
        self.s = s
        self.window = window
        self.project = project
        self.agent = agent
        tab = try s.found(project.tab(of: agent), "the tab of the agent")
        let answerer = try await s.prepare("Somebody who answers from elsewhere connects") {
            try await ScenarioAnswerer(of: s.app.launched.thisMac.engine)
        }
        self.answerer = answerer
        try await s.step("Wait until they see what the agents ask") {
        } expect: {
            try answerer.requireFollowing()
        }
    }

    func goToAgent() async throws {
        try await s.step("Press ⇧⌘[ (Previous Tab)") {
            try s.user.press("{", .command, in: window)
        } expect: {
            try s.requireTyping(into: agent, in: window)
        }
    }

    /// Writes `line` to the agent, which asks about `command` once its tab is out of sight.
    func askOutOfSight(_ line: String, about command: String) async throws -> PendingAsk {
        try await goToAgent()
        var ask: PendingAsk?
        try await s.step("Write “\(line)” and press ⇧⌘] (Next Tab) at once") {
            s.user.type(line + "\n", in: window)
            try s.user.press("}", .command, in: window)
        } expect: {
            try requireStatus(.needsYou)
            _ = try notice(about: command)
            ask = try answerer.openAsk(about: command)
        }
        return try s.found(ask, "the ask")
    }

    func askInSight(_ line: String, about command: String) async throws -> PendingAsk {
        var ask: PendingAsk?
        try await s.step("Write “\(line)”") {
            s.user.type(line + "\n", in: window)
        } expect: {
            try requireStatus(.needsYou)
            try requireScreen("Allow \(command)? (y)")
            ask = try answerer.openAsk(about: command)
        }
        try await requireNoNotice()
        return try s.found(ask, "the ask")
    }

    func answer(
        _ answer: PendingAskAnswer,
        to ask: PendingAsk,
        expect: () async throws -> Void
    ) async throws {
        var outcome: PendingAskOutcome?
        try await s.step("They answer “\(answer.kind.rawValue)” from elsewhere") {
            outcome = try await answerer.answer(answer, to: ask)
        } expect: {
            try ScenarioCheckFailure.requireEqual(outcome, .accepted, "what came of the answer")
            try answerer.requireClosed(ask)
            let notices = needsYouNotices
            try s.check(notices.isEmpty, "no needs you", got: "\(notices.map(\.body))")
            try await expect()
        }
    }

    /// Lets the command `hold ../<gate>` end, or the subagent of `child once ../<gate>` ask.
    func open(_ gate: String) throws {
        try Data().write(to: s.root.repos.appending(path: gate, directoryHint: .notDirectory))
    }

    // MARK: - Checks

    func notice(about command: String) throws -> NoticeView {
        try s.notice(
            "\(agent.kind.displayName) asks to run",
            saying: "\(project.noticeTitle(of: tab)) · \(command)",
            in: window
        )
    }

    private var needsYouNotices: [ScenarioAgentNotice] {
        s.app.store.notices.filter { $0.kind == .needsYou && $0.tabID == tab.id }
    }

    func requireNoNotice() async throws {
        try await s.step("Look for a notice") {
            await s.app.launched.thisMac.engine.waitForQueued()
            await s.app.store.appNotices.hostNotices.caughtUp()
        } expect: {
            try s.check(needsYouNotices.isEmpty, "no needs you", got: "\(needsYouNotices.map(\.body))")
        }
    }

    func requireStatus(_ status: AgentStatus) throws {
        try CodexTabScenario.requireStatus(status, of: agent, s: s)
    }

    func screen(after line: String) throws -> String {
        let screen = try s.ui.screen(of: agent)
        let place = screen.range(of: line, options: .backwards)
        let written = try s.found(place, "“\(line)” in the pane", got: s.tail(screen))
        return String(screen[written.upperBound...])
    }

    func requireScreen(_ text: String) throws {
        let screen = try s.ui.screen(of: agent)
        try s.check(screen.contains(text), "“\(text)” in the pane", got: s.tail(screen))
    }

    func requireNotOnScreen(_ text: String) throws {
        let screen = try s.ui.screen(of: agent)
        try s.check(!screen.contains(text), "no “\(text)” in the pane", got: s.tail(screen))
    }
}
#endif

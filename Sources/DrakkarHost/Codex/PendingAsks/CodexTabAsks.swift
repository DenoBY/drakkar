import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the agent of one Codex tab asks the user: a thread that waits, by a connection for as long as it does; the
/// questions left in the window, by the hooks; a plan, by the turn that ended with it.
final class CodexTabAsks: Sendable {
    private struct Following {
        let number: Int
        let wait: Int
        let task: Task<Void, Never>
    }

    private struct Left {
        let questions: CodexLeftQuestions
        let askedAt: Date
        var id: PendingAsk.ID?
    }

    private struct State {
        var isAnswerable = false
        var session: String?
        var isIdle = false
        var isTurnBeingInterrupted = false
        var waits: [String: Int] = [:]
        var following: [String: Following] = [:]
        var left: [Left] = []
        var plan: PendingAsk.ID?
        var answeredPlan: String?
        var planSearch: Task<Void, Never>?
        private var lastNumber = 0

        mutating func number() -> Int {
            lastNumber += 1
            return lastNumber
        }
    }

    private let pane: String
    private let reach: CodexTabReach
    private let telling: AsyncStream<PendingAskNews>.Continuation
    private let state = Mutex(State())
    let window: CodexWindowRenewal

    init(pane: String, reach: CodexTabReach, telling: AsyncStream<PendingAskNews>.Continuation) {
        self.pane = pane
        self.reach = reach
        self.telling = telling
        window = CodexWindowRenewal(pane: pane, reach: reach)
    }

    func setAnswerable(_ isAnswerable: Bool) {
        state.withLock { state in
            guard state.isAnswerable != isAnswerable else { return }
            state.isAnswerable = isAnswerable
            if isAnswerable {
                for thread in state.waits.keys { follow(thread, &state) }
                tellLeft(&state)
                if state.isIdle { lookForPlan(&state) }
            } else {
                leaveThreads(&state)
                closePlan(&state)
                for index in state.left.indices { close(&state.left[index]) }
            }
        }
    }

    var isTurnBeingInterrupted: Bool { state.withLock(\.isTurnBeingInterrupted) }

    func end() {
        setAnswerable(false)
        state.withLock { $0 = State() }
        window.end()
    }

    // MARK: - What the tab tells

    func note(_ told: AgentLiveNews) {
        state.withLock { state in
            switch told {
            case .running(let live):
                guard let presence = live.first, presence.sessionID == state.session else { return }
                state.waits[presence.sessionID] = nil
                state.isIdle = presence.status == .idle
                state.isTurnBeingInterrupted = false
                window.note(presence.status)
                closePlan(&state)
                if state.isIdle { lookForPlan(&state) }
            case .notice(.event(let event)):
                note(event, &state)
            case .notice:
                break
            }
        }
    }

    private func note(_ event: AgentEvent, _ state: inout State) {
        let thread = event.subagentID ?? event.sessionID
        switch event.kind {
        case .sessionStarted:
            guard state.session != event.sessionID else { return }
            state.session = event.sessionID
            window.shows(event.sessionID)
            state.isIdle = false
            state.waits = [:]
            leaveThreads(&state)
            closePlan(&state)
            closeLeft(&state) { $0.session != event.sessionID }
        case .needsUser:
            if event.subagentID == nil {
                state.isIdle = false
                closePlan(&state)
            }
            window.agentAsks()
            state.waits[thread] = state.number()
            follow(thread, &state)
        default:
            state.waits[thread] = nil
        }
    }

    func note(_ event: CodexHookEvent) {
        window.note(event)
        guard event.subagentID == nil else { return }
        state.withLock { state in
            if let questions = CodexLeftQuestions(event) {
                state.left.append(Left(questions: questions, askedAt: event.receivedAt ?? Date()))
                window.setHasQuestions(true)
                tellLeft(&state)
            }
            switch event.name {
            case .userPromptSubmit:
                closePlan(&state)
                // The window answers one question at a time and keeps the others; any other message is taken for the
                // answer to all, as the status of the agent takes it.
                let answered = event.prompt.flatMap { CodexQuestionReply($0) }.map { Set($0.answers.map(\.call)) }
                closeLeft(&state) { answered?.contains($0.call) ?? true }
            case .interrupt, .sessionEnd:
                state.isTurnBeingInterrupted = event.name == .interrupt
                closeLeft(&state) { $0.session == event.sessionID }
            default:
                break
            }
        }
    }

    func forget(session: String) {
        state.withLock { closeLeft(&$0) { $0.session == session } }
    }

    // MARK: - Threads that wait

    private func follow(_ thread: String, _ state: inout State) {
        guard state.isAnswerable, state.following[thread] == nil, let wait = state.waits[thread] else { return }
        let seat = AgentSeat(pane: pane, session: state.session)
        let number = state.number()
        let task = Task { [weak self] in
            await self?.follow(thread, of: seat)
            self?.ended(thread, number)
        }
        state.following[thread] = Following(number: number, wait: wait, task: task)
    }

    private func follow(_ thread: String, of seat: AgentSeat) async {
        await reach.retry(
            toPane: pane,
            orSay: "What a Codex tab asks is not heard",
            while: { state.withLock { $0.waits[thread] != nil } },
            talk: { link throws(CodexQuestionError) in
                try await CodexWaitingThread(thread, of: seat, over: link, telling: telling) { [weak self] answer in
                    self?.answered(answer, to: thread, of: seat)
                }.follow()
            }
        )
    }

    private func answered(_ answer: PendingAskAnswer, to thread: String, of seat: AgentSeat) {
        guard let session = seat.session else { return }
        if session != thread {
            // Codex closes the question of the session itself.
            window.answeredElsewhere(in: session)
        } else if answer == .deny {
            state.withLock { $0.isTurnBeingInterrupted = true }
        }
    }

    private func leaveThreads(_ state: inout State) {
        for following in state.following.values { following.task.cancel() }
        state.following = [:]
    }

    private func ended(_ thread: String, _ number: Int) {
        state.withLock { state in
            guard let ended = state.following[thread], ended.number == number else { return }
            state.following[thread] = nil
            // It went on and waits again since.
            if state.waits[thread] != ended.wait { follow(thread, &state) }
        }
    }

    // MARK: - Questions left in the window

    private func tellLeft(_ state: inout State) {
        guard state.isAnswerable else { return }
        for index in state.left.indices where state.left[index].id == nil {
            let left = state.left[index]
            let seat = AgentSeat(pane: pane, session: left.questions.session)
            state.left[index].id = tell(left.questions.content, by: seat, at: left.askedAt, offers: [.replies]) {
                await self.give($0, to: left.questions)
            }
        }
    }

    private func give(_ answer: PendingAskAnswer, to questions: CodexLeftQuestions) async -> Bool {
        guard let text = questions.reply(answer),
            state.withLock({ $0.left.contains { $0.questions == questions } })
        else { return false }
        return await handing(text) {
            do throws(CodexQuestionError) {
                let link = try await reach.link(toPane: pane)
                defer { link.close() }
                _ = try await link.ask(questions.steer(text))
                return true
            } catch .refused {
                // The turn that asked is over: the answer starts the next.
                return await courier(to: questions.session).hand(text)
            } catch {
                reach.log?.error("Codex took no answer to its question", error: error)
                return false
            }
        }
    }

    private func courier(to session: String) -> CodexCourier {
        reach.courier(toPane: pane, session: session) { [weak self] in self?.isTurnBeingInterrupted ?? false }
    }

    private func handing(_ text: String, by hand: () async -> Bool) async -> Bool {
        window.hands(text)
        let isTaken = await hand()
        if !isTaken { window.handedNothing(text) }
        return isTaken
    }

    private func closeLeft(_ state: inout State, where isOver: (CodexLeftQuestions) -> Bool) {
        for index in state.left.indices where isOver(state.left[index].questions) { close(&state.left[index]) }
        state.left.removeAll { isOver($0.questions) }
        if state.left.isEmpty { window.setHasQuestions(false) }
    }

    private func close(_ left: inout Left) {
        if let id = left.id { telling.yield(.closed(id)) }
        left.id = nil
    }

    // MARK: - Plans

    private func lookForPlan(_ state: inout State) {
        guard state.isAnswerable, let session = state.session else { return }
        state.planSearch = Task { [weak self, reach, pane] in
            do throws(CodexQuestionError) {
                let link = try await reach.link(toPane: pane)
                defer { link.close() }
                guard let plan = CodexPlan(try await link.ask(CodexPlan.question(of: session))) else { return }
                self?.tell(plan, of: session)
            } catch {
                // A conversation without a turn has no list of them.
                reach.log?.debug("A Codex tab told no plan", detail: ErrorText.of(error))
            }
        }
    }

    private func tell(_ plan: CodexPlan, of session: String) {
        state.withLock { state in
            // Another turn cancels the search under the same lock.
            guard !Task.isCancelled, state.isAnswerable, state.plan == nil, state.answeredPlan != plan.turn else {
                return
            }
            let ask = PendingAsk(
                agent: .codex,
                seat: AgentSeat(pane: pane, session: session),
                closingKeys: CodexPlan.menuKeys,
                receivedAt: Date(),
                content: .plan(PendingAsk.Text(VisibleText.of(plan.text))),
                offers: [.startPlan, .changePlan]
            )
            state.plan = ask.id
            let delivery = PendingAskDelivery {
                await self.give($0, to: plan, in: session)
            } release: {
                self.leave(plan, askedAs: ask.id)
            }
            telling.yield(.appeared(ask, delivery))
        }
    }

    /// The plan is still there when nobody answers any more: only one answered in its window is not asked about again.
    private func leave(_ plan: CodexPlan, askedAs id: PendingAsk.ID) {
        state.withLock { state in
            guard state.plan == id else { return }
            state.plan = nil
            state.answeredPlan = plan.turn
        }
    }

    private func give(_ answer: PendingAskAnswer, to plan: CodexPlan, in session: String) async -> Bool {
        let isTaken: Bool
        switch answer {
        case .changePlan(let text):
            isTaken = await handing(text) {
                await courier(to: session).hand(text)
            }
        case .startPlan:
            isTaken = await handing(CodexPlan.start) {
                do throws(CodexQuestionError) {
                    let link = try await reach.link(toPane: pane)
                    defer { link.close() }
                    return try await CodexPlan.begin(plan, in: session, over: link)
                } catch {
                    reach.log?.error("Codex did not start on its plan", error: error)
                    return false
                }
            }
        default:
            return false
        }
        guard isTaken else { return false }
        state.withLock { $0.answeredPlan = plan.turn }
        window.answeredElsewhere(in: session)
        return true
    }

    private func closePlan(_ state: inout State) {
        state.planSearch?.cancel()
        state.planSearch = nil
        if let id = state.plan { telling.yield(.closed(id)) }
        state.plan = nil
    }

    // MARK: - Telling

    private func tell(
        _ content: PendingAsk.Content,
        by seat: AgentSeat,
        at date: Date,
        offers: [PendingAskAnswer.Kind],
        answer: @escaping @Sendable (PendingAskAnswer) async -> Bool
    ) -> PendingAsk.ID {
        let ask = PendingAsk(agent: .codex, seat: seat, receivedAt: date, content: content, offers: offers)
        telling.yield(.appeared(ask, PendingAskDelivery(answer: answer) {}))
        return ask.id
    }
}

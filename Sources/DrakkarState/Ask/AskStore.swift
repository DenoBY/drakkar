import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

/// Conversations about the code of a place's copies: each a session of an agent that only reads, run on the host of
/// the copy, a question after another.
///
/// A copy has one open conversation the panel shows; the others of the copy wait in its list until switched to or
/// finished. A finished conversation shows only in Sessions.
@MainActor
@Observable
package final class AskStore {
    /// Every conversation of the place's copies, finished ones too, in the order they began.
    package private(set) var conversations: [AskConversation] = []
    /// True once the conversations kept from the last launch are in, or their host could not be asked.
    package private(set) var isRestored = false
    /// The conversations whose answer ended while the panel did not show them.
    package private(set) var unseen: Set<String> = []
    /// The copy whose open conversation the panel shows; `nil` while the panel is closed.
    package private(set) var shownCopy: URL?
    /// The code selected in the editor or in Review's diff, and its copy; `nil` without a selection.
    package private(set) var selection: AskSelection?
    /// The code the next question leaves out: the user dismissed its chip, or a question took it.
    private var leftOut: Set<AskSelection> = []
    /// How the answer to the last question of each conversation goes, by session; done when not here.
    ///
    /// A failure is kept in its message too, so that it shows again after a launch.
    private var answers: [String: AskAnswerState] = [:]
    private var readingFiles: Set<String> = []
    /// What the panel of each copy shows, by its normalized path; the copy's last unfinished conversation when not
    /// here.
    private var picks: [String: AskPick] = [:]
    private var drafts: [String: AskDraft] = [:]
    @ObservationIgnored private let models: AgentModelsStore
    @ObservationIgnored private weak var project: (any AskProject)?
    /// The answers under way, by session.
    @ObservationIgnored private var runs: [String: AskRun] = [:]
    /// The text each conversation's last question went to the agent with, by session, for Ask again.
    @ObservationIgnored private var prompts: [String: String] = [:]
    /// Copies that went before the kept conversations were read, by normalized path.
    @ObservationIgnored private var goneBeforeRestore: Set<String> = []
    @ObservationIgnored private var restoring: Task<Void, Never>?
    /// True while the kept conversations are still to be read: their host could not be asked.
    @ObservationIgnored private var restoreFailed = false
    /// The last call that keeps a change on the host; each waits for the one before.
    @ObservationIgnored private var keeping: Task<Void, Never>?
    /// The normalized paths of the conversations' copies, by the path each conversation names.
    @ObservationIgnored private var copyKeys: [String: String] = [:]

    private static let log = DrakkarLog(.agents)

    init(project: any AskProject, models: AgentModelsStore) {
        self.project = project
        self.models = models
        restore()
    }

    // MARK: - What the panel shows

    /// The copy the panel is about: of the tab in front, or of the file its diff shows, which may be another's.
    package var copy: URL? {
        guard let project else { return nil }
        guard let tab = project.model.activeTab else { return project.model.main.path }
        return tab.reviewDiff?.copy ?? project.workspace(of: tab).path
    }

    /// The unfinished conversations of `copy`, in the order they began: the panel's list to switch between.
    package func conversations(of copy: URL) -> [AskConversation] {
        let wanted = PathKey.normalized(copy)
        return conversations.filter { !$0.isFinished && key(of: $0) == wanted }
    }

    /// The conversation the panel of `copy` shows; `nil` for a new one, which its first question starts.
    package func openConversation(of copy: URL) -> AskConversation? {
        switch picks[PathKey.normalized(copy)] {
        case .new: return nil
        case .conversation(let id):
            if let picked = conversation(id), !picked.isFinished { return picked }
            return conversations(of: copy).last
        case nil: return conversations(of: copy).last
        }
    }

    /// How the answer to the last question of the conversation of `sessionID` goes.
    package func answerState(of sessionID: String) -> AskAnswerState {
        answers[sessionID] ?? .done
    }

    package func activity(of sessionID: String) -> AskActivity {
        readingFiles.contains(sessionID) ? .readingFiles : .thinking
    }

    /// Whether a question may go to the open conversation of `copy`: not while its answer runs.
    package func canSend(in copy: URL) -> Bool {
        guard project?.placeClient != nil else { return false }
        guard let open = openConversation(of: copy) else { return true }
        return answerState(of: open.sessionID) != .running
    }

    /// Whether the panel would open on an answer it did not show yet: the dot on its button.
    package var hasUnseenAnswer: Bool {
        copy.flatMap(unseenConversation) != nil
    }

    private func unseenConversation(of copy: URL) -> AskConversation? {
        conversations(of: copy).last { unseen.contains($0.sessionID) }
    }

    /// Tells which copy's conversation the panel shows, `nil` once it closes: the answers it shows are seen.
    ///
    /// It opens on the conversation with an answer not seen, whichever was picked before.
    package func show(_ copy: URL?) {
        if shownCopy != copy {
            shownCopy = copy
            if let copy, let answered = unseenConversation(of: copy) { open(answered.sessionID) }
            readModels()
        }
        markShownSeen()
    }

    /// The code the next question in `copy` is sent with, the live chip: the selection, else the file in front; `nil`
    /// without them, in another copy, or when it was left out.
    package func liveCode(in copy: URL) -> AskCode? {
        guard let code = codeInFront, !leftOut.contains(code),
            PathKey.normalized(code.copy) == PathKey.normalized(copy)
        else { return nil }
        return code.code
    }

    private var codeInFront: AskSelection? {
        if let selection, selection.front == front { return selection }
        return project?.fileInFront.map { AskSelection(code: $0.code, copy: $0.copy, front: front) }
    }

    /// Takes the code selected in the editor or in Review's diff of `copy`; `nil` once nothing is selected.
    ///
    /// A whole file stands for Ask about file. The selection left out stays out while it is reported again; once
    /// nothing is selected, selecting the same code anew brings its chip back.
    package func select(_ code: AskCode?, in copy: URL) {
        let next = code.map { AskSelection(code: $0, copy: copy, front: front) }
        if selection != next { selection = next }
        if next == nil, leftOut.contains(where: { $0.code.lines != nil }) {
            leftOut = leftOut.filter { $0.code.lines == nil }
        }
    }

    /// Takes `code` for the next question, from a menu or ⇧⌘A: its chip shows even when the same was left out.
    package func askAbout(_ code: AskCode, in copy: URL) {
        select(code, in: copy)
        if let selection { leftOut.remove(selection) }
    }

    /// Leaves the live chip's code out of the next questions: the × of the chip.
    ///
    /// Other code brings a chip again, and so does a new conversation.
    package func dismissLiveCode() {
        if let codeInFront { leftOut.insert(codeInFront) }
    }

    // MARK: - Who answers

    package var agentChoices: [AgentKind] { project?.askChoices ?? [] }

    package var tellsAgents: Bool { Set(agentChoices + conversations.map(\.agent)).count > 1 }

    package func agentOfNew(in copy: URL) -> AgentKind? { draft(in: copy)?.agent }

    private func draft(in copy: URL) -> AskDraft? {
        let choices = agentChoices
        if let picked = drafts[PathKey.normalized(copy)], choices.contains(picked.agent) { return picked }
        return choices.first.map { AskDraft(agent: $0, model: project?.lastAskModel(of: $0)) }
    }

    package func agent(in copy: URL) -> AgentKind? {
        openConversation(of: copy)?.agent ?? agentOfNew(in: copy)
    }

    /// Who answers in `copy`, for the panel to say; `nil` where there is no other agent to tell it from.
    package func agentToTell(in copy: URL) -> AgentKind? {
        guard let agent = agent(in: copy), Set(agentChoices + [agent]).count > 1 else { return nil }
        return agent
    }

    /// Of a new conversation, and of one whose first question found no program.
    package func changeableAgent(in copy: URL) -> AgentKind? {
        guard agentChoices.count > 1 else { return nil }
        guard let open = openConversation(of: copy) else { return agentOfNew(in: copy) }
        return awaitsItsFirstAgent(open) ? open.agent : nil
    }

    /// Gives the next question in `copy` to `agent` and its default model: the one picked is not its own.
    ///
    /// An open conversation whose own agent was not found asks its question again at once.
    package func change(agentIn copy: URL, to agent: AgentKind) {
        guard changeableAgent(in: copy) != nil, agentChoices.contains(agent) else { return }
        guard var open = openConversation(of: copy) else {
            guard agent != agentOfNew(in: copy) else { return }
            drafts[PathKey.normalized(copy)] = AskDraft(agent: agent, model: nil)
            readModels()
            return
        }
        guard open.agent != agent else { return }
        open.agent = agent
        open.model = nil
        replace(open)
        askAgain(open.sessionID)
        readModels()
    }

    private func awaitsItsFirstAgent(_ conversation: AskConversation) -> Bool {
        guard case .programNotFound = answerState(of: conversation.sessionID) else { return false }
        return !conversation.isStarted && conversation.messages.count == 1
    }

    // MARK: - Which model answers

    package func pickedModel(in copy: URL) -> String? {
        guard let open = openConversation(of: copy) else { return draft(in: copy)?.model }
        return open.model
    }

    /// The model the next question in `copy` goes to; `nil` while its agent did not tell its default.
    package func model(in copy: URL) -> AgentModel? {
        guard let agent = agent(in: copy) else { return nil }
        guard let picked = pickedModel(in: copy) else {
            return models.defaultModel(of: agent, on: project?.askMachine)
        }
        return modelChoices(in: copy).first { $0.id == picked }
    }

    /// The models to pick from for the next question in `copy`: a picked one stays though its agent offers it no more.
    package func modelChoices(in copy: URL) -> [AgentModel] {
        guard let agent = agent(in: copy) else { return [] }
        let offered = models.models(of: agent, on: project?.askMachine)
        guard let picked = pickedModel(in: copy), !offered.contains(where: { $0.id == picked }) else { return offered }
        return offered + [AgentModel(id: picked, label: picked)]
    }

    /// Picks the model of the next questions in `copy`, by its id, `nil` for the agent's default; one picked for a new
    /// conversation is what the agent's next new ones begin with.
    package func change(modelIn copy: URL, to id: String?) {
        guard var open = openConversation(of: copy) else {
            guard let agent = agentOfNew(in: copy) else { return }
            drafts[PathKey.normalized(copy)] = AskDraft(agent: agent, model: id)
            project?.keepAskModel(id, of: agent)
            return
        }
        guard open.model != id else { return }
        open.model = id
        replace(open)
        keep(open)
    }

    package func readModels() {
        guard let project, let shownCopy, let agent = agent(in: shownCopy), let client = project.placeClient else {
            return
        }
        models.read(agent, on: project.askMachine, from: client)
    }

    /// The model to name when asking in a session.
    ///
    /// A resumed one goes on by itself with the model it had, not with its agent's default: that is named to it.
    private func modelNamed(to session: AskSession, of conversation: AskConversation) -> String? {
        guard conversation.model == nil, case .resume = session else { return conversation.model }
        return models.defaultModel(of: conversation.agent, on: project?.askMachine)?.id
    }

    // MARK: - Conversations

    /// Starts a new conversation in `copy` (`+`); one whose answer runs goes on into its own conversation.
    package func startNew(in copy: URL) {
        picks[PathKey.normalized(copy)] = .new
        drafts[PathKey.normalized(copy)] = nil
        leftOut = []
        readModels()
    }

    /// Shows the conversation of `sessionID` in the panel of its copy.
    package func open(_ sessionID: String) {
        guard let conversation = conversation(sessionID), !conversation.isFinished else { return }
        picks[key(of: conversation)] = .conversation(sessionID)
        markShownSeen()
        readModels()
    }

    /// Ends the conversation of `sessionID`: it leaves the panel and shows only in Sessions.
    package func finish(_ sessionID: String) {
        guard var conversation = conversation(sessionID), !conversation.isFinished else { return }
        conversation.isFinished = true
        replace(conversation)
        keep(conversation)
        unseen.remove(sessionID)
        leftOut = []
    }

    /// Sends `question` to the open conversation of `copy`, or starts one with it, with the live chip's code: the
    /// chip goes, and the next question leaves that code out.
    ///
    /// - Returns: False when nothing went: an empty question, or an answer of the conversation still runs.
    @discardableResult
    package func send(_ question: String, in copy: URL) -> Bool {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, canSend(in: copy) else { return false }
        let code = liveCode(in: copy)
        let message = AskMessage(question: question, chips: code.map { [$0.chip] } ?? [])
        var conversation: AskConversation
        let session: AskSession
        if var open = openConversation(of: copy) {
            if !open.isStarted {
                renew(&open)
                session = .new(open.sessionID)
            } else {
                session = .resume(open.sessionID)
            }
            conversation = open
            conversation.messages.append(message)
        } else {
            guard let draft = draft(in: copy) else { return false }
            drafts[PathKey.normalized(copy)] = nil
            let id = Self.newSessionID()
            conversation = AskConversation(
                sessionID: id,
                agent: draft.agent,
                model: draft.model,
                copy: copy.path(percentEncoded: false),
                title: Self.title(of: question),
                isStarted: false,
                messages: [message]
            )
            session = .new(id)
        }
        if let code, !conversation.places.contains(code.path) { conversation.places.append(code.path) }
        if conversation.messages.count == 1 { conversations.append(conversation) } else { replace(conversation) }
        picks[PathKey.normalized(copy)] = .conversation(conversation.sessionID)
        if code != nil { dismissLiveCode() }
        let prompt = AskCode.prompt(question, about: code)
        prompts[conversation.sessionID] = prompt
        keep(conversation)
        ask(prompt, session: session, of: conversation)
        readModels()
        return true
    }

    /// Sends the last question of the conversation of `sessionID` again after it failed; a first question, or one
    /// whose session the agent never began, goes to a new session.
    ///
    /// - Returns: False when its answer did not fail.
    @discardableResult
    package func askAgain(_ sessionID: String) -> Bool {
        guard answerState(of: sessionID).canAskAgain, var conversation = conversation(sessionID),
            let last = conversation.messages.last
        else { return false }
        let prompt = prompts[sessionID] ?? AskCode.prompt(last.question, about: last.chips.first.map(AskCode.init))
        conversation.messages[conversation.messages.count - 1].answer = ""
        conversation.messages[conversation.messages.count - 1].failure = nil
        guard conversation.messages.count == 1 || !conversation.isStarted else {
            replace(conversation)
            keep(conversation)
            ask(prompt, session: .resume(sessionID), of: conversation)
            return true
        }
        renew(&conversation)
        prompts[conversation.sessionID] = prompt
        keep(conversation)
        ask(prompt, session: .new(conversation.sessionID), of: conversation)
        return true
    }

    /// Stops the answer under way in the conversation of `sessionID` (Stop): what it wrote so far stays, and the next
    /// question may go once its program is gone.
    ///
    /// When its program outlives the stop, the answer fails and the next question starts a new session: resuming
    /// this one would make a second writer of it.
    package func stop(_ sessionID: String) async {
        guard let run = runs.removeValue(forKey: sessionID) else { return }
        readingFiles.remove(sessionID)
        do throws(HostError) {
            try await host?.stop(run.id)
        } catch {
            Self.log.error("A question did not stop", error: error)
            run.task.cancel()
            guard runs[sessionID] == nil else { return }
            if var conversation = conversation(sessionID), conversation.isStarted {
                conversation.isStarted = false
                replace(conversation)
            }
            return ended(sessionID, run: nil, as: .failed(reason: Self.outlivedStopReason, output: ""))
        }
        run.task.cancel()
        // After the program is gone: the next question resumes the session, not a fork of it.
        if runs[sessionID] == nil { answers[sessionID] = .done }
        if let conversation = conversation(sessionID) { keep(conversation) }
    }

    /// An agent that names its sessions itself has none before it began.
    package func canOpenInTerminal(_ sessionID: String) -> Bool {
        guard let conversation = conversation(sessionID) else { return false }
        return conversation.isStarted || conversation.agent.definition?.newSessionID() != nil
    }

    /// Continues the conversation of `sessionID` in a terminal tab of its copy; it leaves the panel.
    ///
    /// An answer under way stops first, and the tab starts once its program is gone: the tab resumes the session
    /// rather than forking it.
    package func openInTerminal(_ sessionID: String) async {
        guard canOpenInTerminal(sessionID), let project else { return }
        if let run = runs.removeValue(forKey: sessionID) {
            do throws(HostError) {
                try await host?.stop(run.id)
            } catch {
                runs[sessionID] = run
                return Self.log.error("A question did not stop for its terminal", error: error)
            }
            run.task.cancel()
            readingFiles.remove(sessionID)
            answers[sessionID] = .done
        }
        // Re-check after await: the conversation may have been finished, the project closed.
        guard var conversation = conversation(sessionID), !project.model.isClosed else { return }
        if !conversation.isFinished {
            conversation.isFinished = true
            replace(conversation)
            keep(conversation)
        }
        unseen.remove(sessionID)
        let folder = key(of: conversation)
        let model = project.model
        let copy = ([model.main] + model.copies).first { PathKey.normalized($0.path) == folder } ?? model.main
        project.openSession(.resume(sessionID: sessionID), of: conversation.agent, in: copy, directory: copy.path)
    }

    // MARK: - Copies that go

    /// The sessions of every conversation, which no agent's tab takes for its own.
    var sessionIDs: Set<String> {
        Set(conversations.map(\.sessionID))
    }

    /// Finishes the conversations of the copy at `path`, which went.
    func copyGone(_ path: URL) {
        let key = PathKey.normalized(path)
        if !isRestored { goneBeforeRestore.insert(key) }
        finishConversations(ofCopies: [key])
        picks[key] = nil
    }

    /// Finishes the conversations of copies the place's lists no longer hold, after the lists were read.
    func copiesListed() {
        guard isRestored, let model = project?.model else { return }
        let listed = Set(([model.main] + model.copies).map { PathKey.normalized($0.path) })
        let gone = Set(conversations.filter { !$0.isFinished }.map(key(of:))).subtracting(listed)
        finishConversations(ofCopies: gone)
        for key in gone { picks[key] = nil }
    }

    /// Reads the kept conversations again when their host could not be asked before: it answers again.
    func placeAnswers() {
        readModels()
        guard restoreFailed else { return }
        restoreFailed = false
        restore()
    }

    /// Stops the answers under way as the project closes.
    ///
    /// Each keeps what it wrote, failed, so that Ask again sends its question once more after the next launch.
    func close() {
        let stopped = runs
        runs = [:]
        for (sessionID, run) in stopped {
            run.task.cancel()
            ended(sessionID, run: nil, as: .failed(reason: Self.closedReason, output: ""))
        }
    }

    /// Returns once the conversations kept from the last launch are in.
    func restored() async {
        await restoring?.value
    }

    /// Returns once every change made so far is kept on the host.
    func kept() async {
        await keeping?.value
    }

    // MARK: - Private

    /// What shows code in front: the tab in front in Workspaces, with the diff it shows now.
    private var front: AskFront? {
        guard let project, project.isShowingTabs, let tab = project.model.activeTab else { return nil }
        return AskFront(tab: tab.id, content: tab.content)
    }

    /// Why an answer under way when the project closed has no end.
    static let closedReason = "The answer stopped: the project closed."
    /// Why a stopped answer whose program outlived the stop failed.
    static let outlivedStopReason = "The agent's program did not stop: the next question starts a new session."

    private var host: HostAsk? {
        project?.placeClient.map(HostAsk.init)
    }

    private var projectKey: String? {
        project.map { PathKey.normalized($0.model.project.root) }
    }

    private func conversation(_ sessionID: String) -> AskConversation? {
        conversations.first { $0.sessionID == sessionID }
    }

    private func replace(_ conversation: AskConversation) {
        guard let index = conversations.firstIndex(where: { $0.sessionID == conversation.sessionID }) else { return }
        conversations[index] = conversation
    }

    /// Moves `conversation` to a new session, in place of its own, which the agent may never have begun.
    private func renew(_ conversation: inout AskConversation) {
        conversation.isStarted = false
        move(&conversation, to: Self.newSessionID())
    }

    private func move(_ conversation: inout AskConversation, to id: String) {
        let old = conversation.sessionID
        conversation.sessionID = id
        if let index = conversations.firstIndex(where: { $0.sessionID == old }) { conversations[index] = conversation }
        let copy = key(of: conversation)
        if picks[copy] == .conversation(old) { picks[copy] = .conversation(id) }
        answers[id] = answers.removeValue(forKey: old)
        prompts[id] = prompts.removeValue(forKey: old)
        runs[id] = runs.removeValue(forKey: old)
        if unseen.remove(old) != nil { unseen.insert(id) }
        if readingFiles.remove(old) != nil { readingFiles.insert(id) }
        forget(old)
    }

    private func finishConversations(ofCopies keys: Set<String>) {
        let ending = conversations.filter { !$0.isFinished && keys.contains(key(of: $0)) }
        for var conversation in ending {
            conversation.isFinished = true
            replace(conversation)
            keep(conversation)
            unseen.remove(conversation.sessionID)
        }
    }

    private func markShownSeen() {
        guard let shownCopy, let open = openConversation(of: shownCopy), unseen.contains(open.sessionID) else { return }
        unseen.remove(open.sessionID)
    }

    /// Asks `prompt` in `session` on the copy's host and writes the answer into the conversation as it comes.
    private func ask(_ prompt: String, session: AskSession, of conversation: AskConversation) {
        let id = conversation.sessionID
        answers[id] = .running
        readingFiles.remove(id)
        unseen.remove(id)
        guard let host, let projectKey else {
            return ended(id, run: nil, as: .failed(reason: "The copy's machine can't be reached.", output: ""))
        }
        let question = AskQuestion(
            agent: conversation.agent,
            project: projectKey,
            copy: conversation.copy,
            session: session,
            model: modelNamed(to: session, of: conversation),
            text: prompt
        )
        let (runID, lines) = host.ask(question)
        let task = Task { [weak self, asked = id] in
            var id = asked
            var answer = AskAnswerText()
            var outcome: AskAnswerState?
            for await line in lines {
                switch line {
                case .started(let session):
                    id = self?.began(id, as: session, run: runID) ?? id
                    continue
                case .textDelta(let piece):
                    self?.note(.thinking, in: id, run: runID)
                    answer.add(piece: piece)
                case .text(let message):
                    self?.note(.thinking, in: id, run: runID)
                    answer.add(message: message)
                case .reading:
                    self?.note(.readingFiles, in: id, run: runID)
                    continue
                case .finished: outcome = .done
                case .failed(let reason, let output): outcome = .failed(reason: reason, output: output)
                case .programNotFound(let reason): outcome = .programNotFound(reason: reason)
                }
                self?.write(answer.text, to: id, run: runID)
            }
            self?.ended(
                id,
                run: runID,
                as: outcome ?? .failed(reason: "The answer stopped: its machine's connection dropped.", output: "")
            )
        }
        runs[id] = AskRun(id: runID, task: task)
    }

    /// Writes the answer so far into the last message of the conversation whose answer is the run `runID`.
    private func write(_ answer: String, to sessionID: String, run runID: UUID) {
        guard runs[sessionID]?.id == runID, var conversation = conversation(sessionID),
            let last = conversation.messages.indices.last, conversation.messages[last].answer != answer
        else { return }
        conversation.messages[last].answer = answer
        replace(conversation)
    }

    /// An agent that names its sessions itself began `named`: the conversation goes by that from now on.
    private func began(_ sessionID: String, as named: String, run runID: UUID) -> String {
        guard var conversation = conversation(sessionID), !conversation.isStarted else { return sessionID }
        // The stop of this run goes on under the session it knows: the next question starts a new one.
        guard named == sessionID || runs[sessionID]?.id == runID else { return sessionID }
        conversation.isStarted = true
        if named == sessionID { replace(conversation) } else { move(&conversation, to: named) }
        keep(conversation)
        return conversation.sessionID
    }

    private func note(_ activity: AskActivity, in sessionID: String, run runID: UUID) {
        guard runs[sessionID]?.id == runID, activity != self.activity(of: sessionID) else { return }
        switch activity {
        case .readingFiles: readingFiles.insert(sessionID)
        case .thinking: readingFiles.remove(sessionID)
        }
    }

    /// Ends the answer of the run `runID`, unless another took its place or it was stopped.
    private func ended(_ sessionID: String, run runID: UUID?, as outcome: AskAnswerState) {
        if let runID {
            guard runs[sessionID]?.id == runID else { return }
            runs[sessionID] = nil
        }
        readingFiles.remove(sessionID)
        answers[sessionID] = outcome
        guard var conversation = conversation(sessionID) else { return }
        if let last = conversation.messages.indices.last {
            conversation.messages[last].failure = outcome.failure
            replace(conversation)
        }
        keep(conversation)
        let isShown = shownCopy.map { openConversation(of: $0)?.sessionID == sessionID } ?? false
        if !conversation.isFinished, !isShown { unseen.insert(sessionID) }
    }

    /// Reads the conversations kept from the last launch.
    private func restore() {
        guard let host, let projectKey else {
            isRestored = true
            return
        }
        restoring = Task { [weak self] in
            var kept: [AskConversation] = []
            do throws(HostError) {
                kept = try await host.conversations(of: projectKey)
            } catch {
                Self.log.error("Ask's conversations were not read", error: error)
                self?.restoreFailed = true
            }
            self?.adopt(kept)
        }
    }

    /// Takes the kept conversations before those begun while they were read.
    private func adopt(_ kept: [AskConversation]) {
        let begun = sessionIDs
        let restored = kept.filter { !begun.contains($0.sessionID) }
        conversations = restored + conversations
        for conversation in restored {
            if let failure = conversation.messages.last?.failure {
                answers[conversation.sessionID] = AskAnswerState(failure)
            }
        }
        isRestored = true
        finishConversations(ofCopies: goneBeforeRestore)
        goneBeforeRestore = []
        if project?.copiesWereListed == true { copiesListed() }
        readModels()
    }

    /// Keeps `conversation` on the host, after the changes before it.
    private func keep(_ conversation: AskConversation) {
        guard let host, let projectKey else { return }
        chain { () async throws(HostError) in try await host.save(conversation, project: projectKey) }
    }

    /// Drops the conversation of `sessionID` from those kept on the host.
    private func forget(_ sessionID: String) {
        guard let host, let projectKey else { return }
        chain { () async throws(HostError) in try await host.delete(sessionID: sessionID, project: projectKey) }
    }

    private func chain(_ call: @escaping @Sendable () async throws(HostError) -> Void) {
        let previous = keeping
        keeping = Task {
            await previous?.value
            do throws(HostError) {
                try await call()
            } catch {
                Self.log.error("A change to Ask's conversations was not kept", error: error)
            }
        }
    }

    /// The normalized path of the copy of `conversation`; each is resolved once, as the panel reads them on each
    /// layout.
    private func key(of conversation: AskConversation) -> String {
        if let key = copyKeys[conversation.copy] { return key }
        let key = PathKey.normalized(conversation.copy)
        copyKeys[conversation.copy] = key
        return key
    }

    private static func newSessionID() -> String {
        UUID().uuidString.lowercased()
    }

    /// The title of a conversation: its first question on one line, without the backticks of inline code, which
    /// the header and Sessions show as plain text.
    static func title(of question: String) -> String {
        question.replacing("`", with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Code selected in a copy.
package struct AskSelection: Hashable, Sendable {
    package var code: AskCode
    package var copy: URL
    /// What showed it when it was selected: it is live while that stays in front.
    var front: AskFront?
}

/// What shows code in front: a tab and what is in it, as the preview tab goes from file to file.
struct AskFront: Hashable, Sendable {
    var tab: UUID
    var content: TabContent
}

private struct AskDraft {
    var agent: AgentKind
    var model: String?
}

/// What the panel of a copy shows.
private enum AskPick: Hashable {
    /// A new conversation, which its first question starts.
    case new
    case conversation(String)
}

/// An answer under way.
private struct AskRun {
    /// The question's id on the host.
    let id: UUID
    let task: Task<Void, Never>
}

extension AskCode {
    /// The code a chip names, without its text.
    init(_ chip: AskChip) {
        self.init(path: chip.path, lines: chip.lines)
    }
}

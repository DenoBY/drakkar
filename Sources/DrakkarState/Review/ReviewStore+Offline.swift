import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation

/// Review of a place whose server does not answer: the notes written meanwhile wait on this Mac, kept with what the
/// window last knew of the server, and the notes Send gives an agent there wait in its pane; both go once the server
/// answers again.
extension ReviewStore {
    /// True while the place Review shows is on a server that does not answer.
    var isPlaceOffline: Bool {
        guard let project else { return false }
        return project.isServerPlace && !project.places.isLive
    }

    /// The notes that wait on this Mac for the server, as the cache of the server keeps them; `nil` when none do.
    package var heldNotes: HeldReviewNotes? {
        // Notes Send gave wait in the agent's pane even once the server took the others: they are nowhere else.
        guard heldBase != nil || !waitingNotes.isEmpty else { return nil }
        return HeldReviewNotes(base: heldBase ?? keptNotes, notes: currentNotes(), waiting: waitingNotes)
    }

    /// How many notes Send gave the agent of `pane` wait in it for its server to answer.
    package func waitingNoteCount(of pane: PaneModel) -> Int {
        waitingNotes.filter { waits($0, in: pane) }.reduce(0) { $0 + $1.notes.count }
    }

    /// Cancel of the notes waiting in `pane`: they go back to Review, unsent.
    package func cancelWaitingNotes(of pane: PaneModel) {
        let cancelled = waitingNotes.filter { waits($0, in: pane) }
        guard !cancelled.isEmpty else { return }
        waitingNotes.removeAll { waits($0, in: pane) }
        cancelled.forEach(giveBack)
        notesChanged()
        heldNotesChanged()
    }

    /// Send while the place's server does not answer: the window goes to the agent's pane, as Send's does, and the
    /// notes of `copy` leave Review to wait there for the server, after those sent to it before.
    func wait(notesOf copy: WorkspaceModel, for agent: PaneModel?) {
        let notes = notes(of: copy)
        guard !notes.isEmpty, let project else { return }
        guard let pane = sendingAgent(agent, of: copy), let tab = project.tab(of: pane) else {
            return refuseNotRunning(in: copy)
        }
        project.tabState.paneFocused(pane)
        project.tabState.activate(tab)
        holdNotes()
        let key = Self.key(copy)
        if let index = waitingNotes.firstIndex(where: { $0.copy == key && $0.pane == pane.id }) {
            waitingNotes[index].notes += notes
        } else {
            waitingNotes.append(WaitingReviewNotes(copy: key, pane: pane.id, notes: notes))
        }
        notesByCopy[key] = nil
        notesChanged()
        heldNotesChanged()
    }

    /// True when the notes of `waiting` wait in `pane`: those of a Drakkar before panes held them wait in the
    /// running agent of their copy.
    private func waits(_ waiting: WaitingReviewNotes, in pane: PaneModel) -> Bool {
        if let id = waiting.pane { return id == pane.id }
        return copy(withKey: waiting.copy).flatMap(runningAgent(of:)) === pane
    }

    /// The notes of `waiting` back among their copy's in Review, before those written since.
    private func giveBack(_ waiting: WaitingReviewNotes) {
        let written = notesByCopy[waiting.copy] ?? []
        let back = waiting.notes.filter { note in !written.contains { $0.id == note.id } }
        notesByCopy[waiting.copy] = back + written
    }

    /// The project's copy whose ``key(_:)`` is `key`, `nil` when it is gone.
    private func copy(withKey key: String) -> WorkspaceModel? {
        guard let project else { return nil }
        return ([project.main] + project.workspaces).first { Self.key($0) == key }
    }

    /// Takes what this Mac held for the place from the last run: the notes as they were, what the server had, the
    /// notes waiting for their agents.
    func adoptHeld(_ held: HeldReviewNotes) {
        heldBase = held.base
        keptNotes = held.base
        notesByCopy = held.notes.mapValues(\.notes).filter { !$0.value.isEmpty }
        draftPlaces = held.notes.mapValues { $0.drafts.mapValues(\.place) }.filter { !$0.value.isEmpty }
        draftTexts = held.notes.mapValues { $0.drafts.mapValues(\.text) }.filter { !$0.value.isEmpty }
        waitingNotes = held.waiting
    }

    /// Starts holding the notes on this Mac: from now on a change waits here, from what the server last kept.
    func holdNotes() {
        guard heldBase == nil else { return }
        // Changes kept before that the server has not taken wait with the others: it has what was before them.
        let root = project.map { PathKey.normalized($0.project.root) }
        heldBase = root.flatMap { services?.notes?.untaken(project: $0) } ?? keptNotes
    }

    /// Holds on this Mac the changes of the notes the place's server has not taken, before the app quits: they go
    /// to it once it answers, as the notes written while it does not.
    func holdUntaken() {
        guard heldBase == nil, let project,
            services?.notes?.untaken(project: PathKey.normalized(project.project.root)) != nil
        else { return }
        holdNotes()
        heldNotesChanged()
    }

    /// Hands the notes held now to the cache of the place's server.
    func heldNotesChanged() {
        project?.places.heldNotesChanged()
    }

    /// The place's server answers again and its place was read: the notes written meanwhile go to it, then the
    /// waiting ones to their agents.
    func placeAnswers() async {
        await notesReady()
        // Re-check after await: the server may have gone again.
        guard let project, project.places.isLive, !project.isClosed else { return }
        if let base = heldBase, let store = services?.notes {
            let copies = currentNotes()
            heldBase = nil
            keptNotes = copies
            store.keep(copies, project: PathKey.normalized(project.project.root), previous: base)
        }
        heldNotesChanged()
        for (key, pane) in waitingNotes.map({ ($0.copy, $0.pane) }) {
            // Re-check after await: the server may have gone again, the project closed.
            guard project.places.isLive, !project.isClosed else { return }
            await deliverWaiting(copy: key, pane: pane)
        }
        heldNotesChanged()
    }

    /// Types the notes waiting for the agent `pane` of the copy `key` into its prompt once its pane attached again;
    /// they go back to Review when it cannot take them, a notice saying why.
    private func deliverWaiting(copy key: String, pane id: UUID?) async {
        func current() -> Int? { waitingNotes.firstIndex { $0.copy == key && $0.pane == id } }
        guard let index = current() else { return }
        guard let copy = copy(withKey: key) else {
            // The copy is gone, its notes with it.
            waitingNotes.remove(at: index)
            return
        }
        let agent: PaneModel?
        if let id {
            agent = runningAgents(of: copy).first { $0.id == id }
        } else {
            agent = runningAgent(of: copy)
        }
        var attached = true
        // The agent's pane attaches to its session again as the server answers: text typed before is lost.
        if let agent, agent.serverSession != nil, let terminals = project?.services.serverTerminals,
            await !terminals.waitAttached(pane: agent.id, within: Self.attachLimit)
        {
            Self.log.error("A pane did not attach again in time; its waiting notes go back to Review")
            attached = false
        }
        // Re-check after await: the server may have gone again, the project closed, Cancel or another Send changed
        // the notes; while the server is away they wait on.
        guard let project, project.places.isLive, !project.isClosed, let index = current() else { return }
        let waiting = waitingNotes.remove(at: index)
        let sent: Bool
        if let agent, attached, let markdown = ReviewMarkdown.render(waiting.notes) {
            sent = deliver(markdown, to: copy, agent: agent, activating: false)
        } else {
            sent = false
            if agent == nil { refuseNotRunning(in: copy) } else { refuseNotReady(in: copy) }
        }
        guard !sent else { return }
        giveBack(waiting)
        notesChanged()
    }

    /// How long waiting notes wait for their agent's pane to attach after its server answers: a protection.
    static let attachLimit: Duration = .seconds(60)

    /// True for the failure of a call to a server that does not answer.
    static func isOffline(_ error: any Error) -> Bool {
        if case HostError.offline = error { return true }
        return false
    }

    /// Merge of a workspace on `machine`, which does not answer: says why nothing runs, once per click.
    package func refuseMergeOffline(on machine: String) {
        notice = .mergeOffline(machine: machine)
    }
}

/// What Review says of a place whose server does not answer.
package enum ReviewWording {
    /// `Can't merge: dev-1 is offline`.
    package static func mergeOffline(_ machine: String) -> String {
        "Can't merge: \(machine) is offline"
    }

    /// Why Merge waits.
    package static func mergeOfflineDetail(_ machine: String) -> String {
        "Merge and Push run on \(machine), so they wait for the connection. They are not queued."
    }
}

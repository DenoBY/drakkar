import DrakkarModel
import DrakkarServices
import Foundation

/// Review of a place whose server does not answer: the notes written meanwhile wait on this Mac, kept with what the
/// window last knew of the server, and Send when … is back queues them for the copy's agent; both go once the
/// server answers again.
extension ReviewStore {
    /// True while the place Review shows is on a server that does not answer.
    var isPlaceOffline: Bool {
        guard let project else { return false }
        return project.isServerPlace && !project.isPlaceLive
    }

    /// True when the target's notes wait for its server to answer before they go to its agent.
    package var isTargetQueued: Bool {
        target.map { queuedCopies.contains(Self.key($0)) } ?? false
    }

    /// The notes that wait on this Mac for the server, as the cache of the server keeps them; `nil` when none do.
    package var heldNotes: HeldReviewNotes? {
        guard let base = heldBase else { return nil }
        return HeldReviewNotes(base: base, notes: currentNotes(), queued: queuedCopies.sorted())
    }

    /// Send when … is back: the target's notes go to its agent once its server answers; at once when it does now.
    package func queueNotes() {
        guard let target, notesMarkdown != nil else { return }
        guard isPlaceOffline else {
            sendNotes()
            return
        }
        holdNotes()
        queuedCopies.insert(Self.key(target))
        heldNotesChanged()
    }

    /// Cancel of the waiting notes: they stay on the target, unsent.
    package func cancelQueuedNotes() {
        guard let target, queuedCopies.remove(Self.key(target)) != nil else { return }
        heldNotesChanged()
    }

    /// Takes what this Mac held for the place from the last run: the notes as they were, what the server had, the
    /// queue.
    func adoptHeld(_ held: HeldReviewNotes) {
        heldBase = held.base
        keptNotes = held.base
        notesByCopy = held.notes.mapValues(\.notes).filter { !$0.value.isEmpty }
        draftPlaces = held.notes.mapValues { $0.drafts.mapValues(\.place) }.filter { !$0.value.isEmpty }
        draftTexts = held.notes.mapValues { $0.drafts.mapValues(\.text) }.filter { !$0.value.isEmpty }
        queuedCopies = Set(held.queued)
    }

    /// Starts holding the notes on this Mac: from now on a change waits here, from what the server last kept.
    func holdNotes() {
        if heldBase == nil { heldBase = keptNotes }
    }

    /// Hands the notes held now to the cache of the place's server.
    func heldNotesChanged() {
        project?.heldNotesChanged()
    }

    /// The place's server answers again and its place was read: the notes written meanwhile go to it, then the
    /// queued ones to their agents.
    func placeAnswers() async {
        await notesReady()
        // Re-check after await: the server may have gone again.
        guard let project, project.isPlaceLive, !project.isClosed else { return }
        if let base = heldBase, let store = services?.notes {
            let copies = currentNotes()
            heldBase = nil
            keptNotes = copies
            store.keep(copies, project: PathKey.normalized(project.project.root), previous: base)
        }
        let queued = queuedCopies
        queuedCopies = []
        heldNotesChanged()
        guard !queued.isEmpty else { return }
        // The panes of the place attach to their sessions again as the server answers: typed before, text is lost.
        try? await Task.sleep(for: Self.attachGrace)
        for key in queued.sorted() {
            // Re-check after await: the copy may be gone, or its notes cleared meanwhile.
            guard project.isPlaceLive,
                let copy = ([project.main] + project.workspaces).first(where: { Self.key($0) == key })
            else { continue }
            send(notesOf: copy, activating: false)
        }
    }

    /// How long after its server answers again the place's panes get to attach before queued notes are typed in.
    static let attachGrace: Duration = .seconds(1)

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

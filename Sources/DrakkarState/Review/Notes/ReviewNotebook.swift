import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the notes of a review need from it.
@MainActor
protocol ReviewNotebookDelegate: AnyObject {
    /// The working copy being reviewed.
    var target: WorkspaceModel? { get }
    /// The commit Review shows in place of the target's changes, `nil` for the changes.
    var shownCommit: Commit? { get }
    /// The services of the place's machine, serving its project.
    var services: ReviewServices? { get }
    /// True while the place Review shows is on a server that does not answer.
    var isPlaceOffline: Bool { get }
    /// The latest outcome of the review.
    var notice: ReviewNotice? { get set }
    /// The name Review shows for a copy.
    func name(of workspace: WorkspaceModel) -> String
    /// The agent of a copy when it runs, the one that had focus last.
    func runningAgent(of workspace: WorkspaceModel) -> PaneModel?
    /// The running agents of a copy in tab order.
    func runningAgents(of workspace: WorkspaceModel) -> [PaneModel]
}

@MainActor
protocol ReviewNotebookProject: AnyObject {
    var project: Project { get }
    var main: WorkspaceModel { get }
    var workspaces: [WorkspaceModel] { get }
    var services: StoreServices { get }
    var isClosed: Bool { get }
    func tab(of pane: PaneModel) -> TabModel?
    var agentFocus: any ReviewAgentFocus { get }
    var heldNotesPlace: any ReviewHeldNotesPlace { get }
    func type(_ text: String, into pane: PaneModel, through center: ReviewCenter?) -> Bool
}

extension ProjectStore: ReviewNotebookProject {
    var agentFocus: any ReviewAgentFocus { tabState }
    var heldNotesPlace: any ReviewHeldNotesPlace { places }
}

@MainActor
protocol ReviewAgentFocus: AnyObject {
    func paneFocused(_ pane: PaneModel)
    func activate(_ tab: TabModel)
}

extension ProjectTabs: ReviewAgentFocus {}

@MainActor
protocol ReviewHeldNotesPlace: AnyObject {
    var isLive: Bool { get }
    var cachedHeldNotes: HeldReviewNotes? { get set }
    func heldNotesChanged()
}

extension TabPlaces: ReviewHeldNotesPlace {}

/// The notes of a review on the lines of its copies and commits, their drafts, what is kept of them between
/// launches, and the notes that wait on this Mac while the place's server does not answer.
@MainActor
@Observable
package final class ReviewNotebook {
    var notesByCopy: [String: [LineNote]] = [:]
    /// Where the drafts of each copy are, by file; their text is apart, so typing does not redraw Review.
    var draftPlaces: [String: [String: NoteDraft.Place]] = [:]
    @ObservationIgnored var draftTexts: [String: [String: String]] = [:]
    /// Notes on commits, by ``commitKey(_:_:)``: apart from the copy's own, whose line numbers are another
    /// file's; never kept between launches.
    var commitNotes: [String: [LineNote]] = [:]
    /// Drafts on the files of commits, by ``commitKey(_:_:)`` and file, as ``draftPlaces`` and ``draftTexts`` are.
    var commitDraftPlaces: [String: [String: NoteDraft.Place]] = [:]
    @ObservationIgnored var commitDraftTexts: [String: [String: String]] = [:]
    /// The read of the notes and drafts kept from the last launch.
    @ObservationIgnored var notesRestore: Task<Void, Never>?
    /// True once the kept notes are in, or when nothing keeps them.
    @ObservationIgnored var notesRestored = false
    /// Copies forgotten while the kept notes were read: their kept notes are not taken.
    @ObservationIgnored var forgottenBeforeRestore: Set<String> = []
    /// Notes or drafts changed while the kept ones were read, to be kept once they are in.
    @ObservationIgnored var notesChangedBeforeRestore = false
    /// The notes and drafts as the host keeps them, as far as the notebook knows: the next change goes from them.
    @ObservationIgnored var keptNotes: [String: CopyReviewNotes] = [:]
    /// What the server of the place last kept while the notes wait on this Mac for it to answer; `nil` while they go
    /// to it as they change.
    @ObservationIgnored var heldBase: [String: CopyReviewNotes]?
    /// The notes Send gave agents while the place's server did not answer: they wait in the agent's pane and go
    /// to it once the server answers again.
    var waitingNotes: [WaitingReviewNotes] = []

    @ObservationIgnored private(set) weak var project: (any ReviewNotebookProject)?
    @ObservationIgnored private weak var center: ReviewCenter?
    /// The review whose notes these are.
    @ObservationIgnored weak var delegate: (any ReviewNotebookDelegate)?

    init(project: any ReviewNotebookProject, center: ReviewCenter) {
        self.project = project
        self.center = center
    }

    var target: WorkspaceModel? { delegate?.target }
    var services: ReviewServices? { delegate?.services }

    /// Drops what is kept for the copy whose key is `key`: its notes and drafts, also those kept for the next
    /// launch, and those on its commits.
    func forget(copy key: String) {
        if notesByCopy[key] != nil { notesByCopy[key] = nil }
        if draftPlaces[key] != nil { draftPlaces[key] = nil }
        draftTexts[key] = nil
        forgetKeptNotes(ofCopy: key)
        let commits = Self.commitKeyPrefix(of: key)
        commitNotes = commitNotes.filter { !$0.key.hasPrefix(commits) }
        commitDraftPlaces = commitDraftPlaces.filter { !$0.key.hasPrefix(commits) }
        commitDraftTexts = commitDraftTexts.filter { !$0.key.hasPrefix(commits) }
    }

    /// Where notes and drafts on `hash` shown in `workspace` are kept.
    static func commitKey(_ workspace: WorkspaceModel, _ hash: String) -> String {
        commitKeyPrefix(of: ReviewStore.key(workspace)) + hash
    }

    /// The start of the keys of notes on commits of the copy with the key `copy`.
    static func commitKeyPrefix(of copy: String) -> String {
        copy + "\u{0}"
    }

    /// Notes on what Review shows, in the order they were written: the target's changes, or the commit it shows.
    package var notes: [LineNote] {
        guard let target else { return [] }
        guard let commit = delegate?.shownCommit else { return notes(of: target) }
        return commitNotes[Self.commitKey(target, commit.hash)] ?? []
    }

    /// Notes on a working copy.
    package func notes(of workspace: WorkspaceModel) -> [LineNote] {
        notesByCopy[ReviewStore.key(workspace)] ?? []
    }

    /// Notes on a file of the target.
    package func notes(inFile path: String) -> [LineNote] {
        notes.filter { $0.note.path == path }
    }

    /// The notes shown as one markdown message, `nil` without notes; those on a commit say which commit their line
    /// numbers are of.
    package var notesMarkdown: String? {
        guard let commit = delegate?.shownCommit else { return ReviewMarkdown.render(notes) }
        let title = ReviewMarkdown.commitTitle(hash: GitText.short(commit.hash), subject: commit.subject)
        return ReviewMarkdown.render(notes, title: title)
    }

    /// Adds a note on a line of the target.
    ///
    /// - Parameters:
    ///   - path: File of the line.
    ///   - line: Line number: in the new file, or in the old one for a removed line.
    ///   - onRemovedLine: True for a removed line.
    ///   - code: Text of the line, quoted in the markdown.
    ///   - text: The note.
    /// - Returns: The note, `nil` when the text is empty or nothing is reviewed.
    @discardableResult
    package func addNote(path: String, line: Int, onRemovedLine: Bool, code: String, text: String) -> LineNote? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target != nil, !trimmed.isEmpty else { return nil }
        let note = LineNote(
            note: ReviewNote(path: path, line: line, code: code, text: trimmed, isOnRemovedLine: onRemovedLine),
            onRemovedLine: onRemovedLine
        )
        changeNotes { $0.append(note) }
        return note
    }

    /// Adds a note on a range of lines of the target, sent with its rows quoted.
    ///
    /// - Parameters:
    ///   - excerpt: The picked rows; the note covers their new-file lines.
    ///   - block: The rows as they go out, from ``DiffExcerpt/block(asDiff:newFileLines:)``.
    ///   - rowLine: The last picked row, where the note shows: its old number when it is removed.
    ///   - onRemovedLine: True when that row is removed.
    ///   - text: The note.
    /// - Returns: The note, `nil` when the text is empty, no rows are picked or nothing is reviewed.
    @discardableResult
    package func addRangeNote(
        _ excerpt: DiffExcerpt,
        block: String,
        rowLine: Int,
        onRemovedLine: Bool,
        text: String
    ) -> LineNote? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target != nil, let lines = excerpt.lines, !trimmed.isEmpty else { return nil }
        let note = LineNote(
            note: ReviewNote(
                path: excerpt.path,
                line: lines.lowerBound,
                code: "",
                text: trimmed,
                endLine: lines.upperBound,
                block: block
            ),
            onRemovedLine: onRemovedLine,
            rowLine: rowLine,
            rows: excerpt.rows
        )
        changeNotes { $0.append(note) }
        return note
    }

    /// Adds back a note that was sent or cleared while it was being edited, with the new text.
    ///
    /// It keeps its rows, quoted code and block, and gets a new id: the note sent was another one.
    ///
    /// - Parameters:
    ///   - note: The note as it was when the edit began, on the row it shows under now.
    ///   - text: The edited text.
    /// - Returns: The note, `nil` when the text is empty or nothing is reviewed.
    @discardableResult
    package func restoreNote(_ note: LineNote, text: String) -> LineNote? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target != nil, !trimmed.isEmpty else { return nil }
        var restored = note
        restored.note.id = UUID()
        restored.note.text = trimmed
        changeNotes { $0.append(restored) }
        return restored
    }

    /// Changes the text of a note; empty text removes it.
    package func updateNote(_ id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            removeNote(id)
            return
        }
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        changeNotes { $0[index].note.text = trimmed }
    }

    /// Removes a note.
    package func removeNote(_ id: UUID) {
        changeNotes { $0.removeAll { $0.id == id } }
    }

    /// Removes every note shown: the target's, or those on the commit it shows.
    package func clearNotes() {
        changeNotes { $0 = [] }
    }

    /// Changes the notes shown: the target's own, kept between launches, or those on the commit it shows.
    private func changeNotes(_ change: (inout [LineNote]) -> Void) {
        guard let target else { return }
        if let commit = delegate?.shownCommit {
            let key = Self.commitKey(target, commit.hash)
            var notes = commitNotes[key] ?? []
            change(&notes)
            commitNotes[key] = notes.isEmpty ? nil : notes
            return
        }
        let key = ReviewStore.key(target)
        var notes = notesByCopy[key] ?? []
        change(&notes)
        notesByCopy[key] = notes.isEmpty ? nil : notes
        notesChanged()
    }

    /// Types all notes shown as one message into the prompt of `agent`, or of the target's running agent for `nil`,
    /// and switches to its pane, which so becomes the agent Send picks next.
    ///
    /// The notes are cleared once sent; while the place's server does not answer they wait in the agent's pane for
    /// it. Without a running agent a notice says why nothing was sent.
    package func sendNotes(to agent: PaneModel? = nil) {
        guard let target else { return }
        // Notes on a commit live only in this window: they go now or stay.
        if delegate?.shownCommit != nil {
            guard let markdown = notesMarkdown, deliver(markdown, to: target, agent: agent, activating: true) else {
                return
            }
            clearNotes()
        } else if delegate?.isPlaceOffline == true {
            wait(notesOf: target, for: agent)
        } else {
            send(notesOf: target, activating: true, agent: agent)
        }
    }

    /// Types the notes of `copy` as one message into the prompt of its running agent and clears them.
    ///
    /// - Parameters:
    ///   - copy: The copy whose notes go.
    ///   - activating: Switches to the agent's pane, as Send does.
    ///   - agent: The agent they go to; `nil` for the copy's running agent.
    func send(notesOf copy: WorkspaceModel, activating: Bool, agent: PaneModel? = nil) {
        guard let markdown = ReviewMarkdown.render(notes(of: copy)),
            deliver(markdown, to: copy, agent: agent, activating: activating)
        else { return }
        notesByCopy[ReviewStore.key(copy)] = nil
        notesChanged()
    }

    /// Types `markdown` into the prompt of a running agent of `copy`; a notice says why when it cannot.
    ///
    /// - Parameters:
    ///   - markdown: The message.
    ///   - copy: The copy the notes were written on.
    ///   - agent: The agent it goes to; `nil` for the copy's running agent.
    ///   - activating: Switches to the agent's pane, as Send does.
    /// - Returns: True when the text went to the agent.
    func deliver(_ markdown: String, to copy: WorkspaceModel, agent: PaneModel?, activating: Bool) -> Bool {
        guard let project else { return false }
        guard let pane = sendingAgent(agent, of: copy), let tab = project.tab(of: pane) else {
            refuseNotRunning(in: copy)
            return false
        }
        if activating {
            // Focus makes it the agent Send picks next.
            project.agentFocus.paneFocused(pane)
            project.agentFocus.activate(tab)
        }
        guard project.type(markdown, into: pane, through: center) else {
            refuseNotReady(in: copy)
            return false
        }
        return true
    }

    /// Says the notes were not sent to `copy`, as its agent's terminal cannot take them yet.
    func refuseNotReady(in copy: WorkspaceModel) {
        let name = delegate?.name(of: copy) ?? copy.name
        delegate?.notice = .failure(title: "Notes not sent", detail: "The terminal of \(name) is not ready yet.")
    }

    /// The agent the notes of `copy` go to: `agent` while it runs there, or the copy's running agent for `nil`;
    /// `nil` when that one does not run.
    func sendingAgent(_ agent: PaneModel?, of copy: WorkspaceModel) -> PaneModel? {
        guard let agent else { return delegate?.runningAgent(of: copy) }
        return delegate?.runningAgents(of: copy).first { $0 === agent }
    }

    /// Says nothing was sent to `copy`, as no agent runs there to take the notes.
    func refuseNotRunning(in copy: WorkspaceModel) {
        let agent = AgentKind.defaultAgent.name
        let name = delegate?.name(of: copy) ?? copy.name
        delegate?.notice = .failure(
            title: "\(agent) is not running",
            detail: "Nothing was sent; the notes stay. Start \(agent) in \(name), then send again."
        )
    }
}
